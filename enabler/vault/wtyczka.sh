#!/bin/bash
# wtyczka.sh — instaluje wtyczkę modular-context do vaulta i włącza ją na liście wtyczek Obsidiana.
#
#   wtyczka.sh --vault <ścieżka> --zrodlo <katalog z 4 plikami> [--na-sucho]
#   wtyczka.sh --vault <ścieżka> --przez-pakiet <scripts/zainstaluj-wtyczke.sh> [--na-sucho]
#   wtyczka.sh --vault <ścieżka> --przywroc [--na-sucho]
#
# Etap 1: kopiuje main.js, styles.css, manifest.json, mcp-server.js z --zrodlo do
#   <vault>/.obsidian/plugins/modular-context/. data.json (ustawienia i dane kont) zostaje nietknięty.
#   Bez cofania wersji: gdy oba manifest.json mają wersję, wtyczka w vaulcie w tej samej wersji dostaje tylko
#   brakujące pliki, a nowsza (np. z BRAT) zostaje bez zmian; pliki idą tylko z wersji wyższej.
# Etap 2 (punkt styku z WP-PAKIET.md §6.2): --przez-pakiet przekazuje budowę i podmianę plików
#   skryptowi pakietu (ten sam układ kopii), a tu zostaje tylko wpis w community-plugins.json.
# Kopia poprzedniej wersji zawsze poza vaultem: ~/modularOS-kopie/wtyczka-<nazwa vaulta>-<czas>/
#   (jak w pakiecie), plus _obsidian/community-plugins.json z tej chwili.
# Każda kopia zapisuje VAULT (ścieżka vaulta po rozwiązaniu dowiązań) i NA-LISCIE (czy id było już na
#   liście wtyczek), więc dwa vaulty o tej samej nazwie nie mieszają kopii.
# --przywroc cofa ostatnią niecofniętą instalację w TYM vaulcie: cztery pliki z jej kopii (albo, jeśli
#   wtyczki wcześniej nie było, folder wtyczki trafia do kopii, nigdy rm). Na liście wtyczek zmienia tylko
#   własny wpis: usuwa id modular-context, gdy przed instalacją go nie było; inne wtyczki dodane w
#   międzyczasie zostają. Przed zmianą robi kopię stanu bieżącego (PRZED-COFNIECIEM). Kolejne
#   --przywroc cofa wcześniejszą instalację; gdy nie ma czego cofać, kod 0 bez zmian.
# Kody: 0 · 2 · 12 (brak Pythona) · 20 · 21 (pliki po kopii różne od źródła) · 22 (źródło albo lista
#   wtyczek o nieoczekiwanym kształcie; nic nie zmieniono).
set -u
TU=$(cd "$(dirname "$0")" && pwd)
. "$TU/lib/wspolne.sh"

ID=modular-context
PLIKI="main.js styles.css manifest.json mcp-server.js"
VAULT="" ZRODLO="" PAKIET="" PRZYWROC=0
while [ $# -gt 0 ]; do
    case "$1" in
        --vault) VAULT=${2:-}; shift 2 ;;
        --zrodlo) ZRODLO=${2:-}; shift 2 ;;
        --przez-pakiet) PAKIET=${2:-}; shift 2 ;;
        --przywroc) PRZYWROC=1; shift ;;
        --na-sucho) MO_NA_SUCHO=1; shift ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
        *) mo_die 2 "Unknown option: $1" ;;
    esac
done
mo_guard_base
[ -n "$VAULT" ] || mo_die 2 "Missing --vault <folder>."
VAULT=$(mo_abs "$VAULT")
[ -d "$VAULT" ] || mo_die 2 "$(mo_tilde "$VAULT") is not a folder."
KOPIE=$(mo_kopie)
mo_guard_path "$VAULT" "$KOPIE"
OBS="$VAULT/.obsidian"
CEL="$OBS/plugins/$ID"
LISTA="$OBS/community-plugins.json"
BAZA="$KOPIE/wtyczka-$(basename "$VAULT")"
mo_need_python
VREAL=$("$MO_PY" -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$VAULT") || mo_die 1 "Could not resolve the vault path."

# community-plugins.json: dopisz / usuń id, zachowując pozostałe wpisy i ich kolejność.
lista() {
    "$MO_PY" -I - "$1" "$LISTA" "$ID" <<'PY'
import json, os, sys
op, path, pid = sys.argv[1:4]
items = []
if os.path.exists(path):
    try:
        with open(path, encoding="utf-8") as f:
            items = json.load(f)
    except Exception:
        sys.exit(22)
    if not isinstance(items, list) or not all(isinstance(x, str) for x in items):
        sys.exit(22)
if op == "check":
    sys.exit(0)
if op == "has":
    sys.exit(0 if pid in items else 1)
new = list(items)
if op == "add" and pid not in new:
    new.append(pid)
if op == "remove":
    new = [x for x in new if x != pid]
if new == items and os.path.exists(path):
    sys.exit(0)
os.makedirs(os.path.dirname(path), exist_ok=True)
tmp = path + ".tmp.%d" % os.getpid()
with open(tmp, "w", encoding="utf-8") as f:
    f.write(json.dumps(new, indent=2, ensure_ascii=False))
os.replace(tmp, path)
PY
}

# Plugin version from manifest.json (X.Y.Z with an optional -suffix); empty when missing or of another shape.
wersja() {
    [ -f "$1" ] || return 0
    "$MO_PY" -I -c 'import json,re,sys
v=json.load(open(sys.argv[1])).get("version")
print(v if isinstance(v,str) and re.fullmatch(r"\d{1,9}\.\d{1,9}\.\d{1,9}(-[0-9A-Za-z.-]+)?",v) else "")' "$1" 2>/dev/null || true
}
# Prints lower, equal or newer: the vault version against the source version (a -suffix is below the same X.Y.Z).
porownaj() {
    "$MO_PY" -I -c 'import sys
def k(v):
    b, _, s = v.partition("-")
    return tuple(int(x) for x in b.split(".")) + ((1,) if not s else (0,))
a, b = k(sys.argv[1]), k(sys.argv[2])
print("lower" if a < b else "newer" if a > b else "equal")' "$1" "$2"
}

lista check
[ $? = 0 ] || mo_die 22 "$(mo_tilde "$LISTA") has a shape this script does not know, so nothing was changed."

if [ "$PRZYWROC" = 1 ]; then
    # Najnowsza niecofnięta kopia z instalacji w tym vaulcie (kopie pakietu i kopie „przed cofnięciem” pomijane).
    OST=""
    while IFS= read -r k; do
        [ -n "$k" ] || continue
        [ -f "$k/VAULT" ] && [ ! -e "$k/COFNIETO" ] && [ ! -e "$k/PRZED-COFNIECIEM" ] || continue
        [ "$(cat "$k/VAULT")" = "$VREAL" ] && OST=$k
    done <<EOF
$(mo_kopie_lista "$BAZA")
EOF
    [ -n "$OST" ] || { mo_say "Nothing to undo: setup did not install the plugin in $(mo_tilde "$VAULT")."; exit 0; }
    NA_LISCIE=$(cat "$OST/NA-LISCIE" 2>/dev/null || echo 0)
    if [ "$MO_NA_SUCHO" = 1 ]; then
        if [ -f "$OST/BRAK" ]; then
            mo_say "would move $(mo_tilde "$CEL") aside to $(mo_tilde "$OST")/installed-later"
        else
            mo_say "would back up $(mo_tilde "$CEL") to $(mo_tilde "$BAZA")-<time>/ and restore the plugin files from $(mo_tilde "$OST")"
        fi
        [ "$NA_LISCIE" = 1 ] || mo_say "would remove only \"$ID\" from $(mo_tilde "$LISTA"); other plugins stay"
        exit 0
    fi
    if [ -f "$OST/BRAK" ]; then
        if [ -d "$CEL" ]; then
            ODS="$OST/installed-later"; n=2
            while [ -e "$ODS" ]; do ODS="$OST/installed-later-$n"; n=$((n + 1)); done
            mv "$CEL" "$ODS" || mo_die 20 "Could not move the plugin folder aside."
        fi
    else
        PRZED=$(mo_nowa_kopia "$BAZA") || mo_die 20 "Could not create a backup folder in $(mo_tilde "$KOPIE")."
        : > "$PRZED/PRZED-COFNIECIEM"
        printf '%s\n' "$VREAL" > "$PRZED/VAULT"
        if [ -d "$CEL" ]; then
            (cd "$CEL" && tar -cf - .) | (cd "$PRZED" && tar -xpf -) || mo_die 20 "Could not back up the current plugin folder."
        fi
        mkdir -p "$CEL" || mo_die 20 "Could not create $(mo_tilde "$CEL")."
        for f in $PLIKI; do
            [ -f "$OST/$f" ] || continue
            mo_atomic_copy "$OST/$f" "$CEL/$f" || mo_die 20 "Could not restore $f; the current files are in $(mo_tilde "$PRZED")."
        done
    fi
    if [ "$NA_LISCIE" != 1 ]; then
        lista remove || mo_die 20 "Could not update the plugin list."
    fi
    : > "$OST/COFNIETO" || mo_die 20 "Could not mark the backup as undone."
    if [ -f "$OST/BRAK" ]; then
        mo_say "Restored: the plugin was not installed before; its folder is kept in $(mo_tilde "$OST")."
    else
        mo_say "Restored the plugin from $(mo_tilde "$OST"). Restart Obsidian to load it."
    fi
    exit 0
fi

if [ -n "$PAKIET" ] && [ -n "$ZRODLO" ]; then
    mo_die 2 "Use --zrodlo or --przez-pakiet, not both."
fi
if [ -z "$PAKIET" ]; then
    [ -n "$ZRODLO" ] || mo_die 2 "Missing --zrodlo <folder with main.js, styles.css, manifest.json, mcp-server.js>."
    ZRODLO=$(mo_abs "$ZRODLO")
    for f in $PLIKI; do
        [ -f "$ZRODLO/$f" ] || mo_die 22 "$(mo_tilde "$ZRODLO") has no $f. Nothing was changed."
    done
    "$MO_PY" -I -c 'import json,sys; m=json.load(open(sys.argv[1])); sys.exit(0 if m.get("id")==sys.argv[2] else 1)' \
        "$ZRODLO/manifest.json" "$ID" 2>/dev/null \
        || mo_die 22 "$(mo_tilde "$ZRODLO")/manifest.json is not the $ID plugin. Nothing was changed."
else
    [ -x "$PAKIET" ] || mo_die 12 "The package script $(mo_tilde "$PAKIET") is missing or not executable."
fi

# Never a downgrade: which files go to the vault.
KOPIUJ=$PLIKI
if [ -z "$PAKIET" ]; then
    VV=$(wersja "$CEL/manifest.json"); SV=$(wersja "$ZRODLO/manifest.json")
    if [ -n "$VV" ] && [ -n "$SV" ]; then
        case "$(porownaj "$VV" "$SV")" in
            newer)
                KOPIUJ=""
                mo_say "The plugin in the vault ($VV) is newer than this copy ($SV), so its files stay as they are." ;;
            equal)
                KOPIUJ=""
                for f in $PLIKI; do [ -f "$CEL/$f" ] || KOPIUJ="$KOPIUJ $f"; done
                KOPIUJ=${KOPIUJ# }
                mo_say "The plugin in the vault is already $VV$([ -z "$KOPIUJ" ] || echo "; adding the missing $KOPIUJ")." ;;
        esac
    fi
    if [ -z "$KOPIUJ" ] && lista has; then
        mo_say "Nothing to change: the plugin is on Obsidian's list."
        exit 0
    fi
fi

if [ "$MO_NA_SUCHO" = 1 ]; then
    [ -d "$CEL" ] && mo_say "would back up $(mo_tilde "$CEL") to $(mo_tilde "$BAZA")-<time>/"
    if [ -n "$PAKIET" ]; then
        mo_plan "\"$PAKIET\" \"$VAULT\""
    else
        [ -z "$KOPIUJ" ] || mo_say "would copy $KOPIUJ to $(mo_tilde "$CEL")"
    fi
    mo_say "would add \"$ID\" to $(mo_tilde "$LISTA")"
    exit 0
fi

# Kopia poza vaultem (zawsze nowa); przy pierwszej instalacji znacznik BRAK.
NA_LISCIE=0
lista has && NA_LISCIE=1
KOPIA=$(mo_nowa_kopia "$BAZA") || mo_die 20 "Could not create a backup folder in $(mo_tilde "$KOPIE")."
printf '%s\n' "$VREAL" > "$KOPIA/VAULT" && printf '%s\n' "$NA_LISCIE" > "$KOPIA/NA-LISCIE" \
    || mo_die 20 "Could not write the backup notes."
if [ -d "$CEL" ]; then
    (cd "$CEL" && tar -cf - .) | (cd "$KOPIA" && tar -xpf -) || mo_die 20 "Could not back up the plugin folder."
else
    : > "$KOPIA/BRAK"
fi
if [ -f "$LISTA" ]; then
    mkdir -p "$KOPIA/_obsidian" && cp -p "$LISTA" "$KOPIA/_obsidian/community-plugins.json"
fi

if [ -n "$PAKIET" ]; then
    mo_plan "\"$PAKIET\" \"$VAULT\""
    "$PAKIET" "$VAULT" || mo_die 20 "The package script failed; the previous plugin is in $(mo_tilde "$KOPIA")."
else
    mkdir -p "$CEL" || mo_die 20 "Could not create $(mo_tilde "$CEL")."
    for f in $KOPIUJ; do
        mo_atomic_copy "$ZRODLO/$f" "$CEL/$f" || mo_die 20 "Could not copy $f; the previous plugin is in $(mo_tilde "$KOPIA")."
    done
    for f in $KOPIUJ; do
        cmp -s "$ZRODLO/$f" "$CEL/$f" || mo_die 21 "$f in the vault differs from the source after copying."
    done
fi
lista add || mo_die 20 "Could not add the plugin to $(mo_tilde "$LISTA")."
lista has || mo_die 21 "The plugin list does not contain $ID after the update."
mo_say "Plugin installed in $(mo_tilde "$CEL"). Backup: $(mo_tilde "$KOPIA")."
mo_say "In Obsidian: restart it, then \"Trust author and enable plugins\" if it asks."
exit 0
