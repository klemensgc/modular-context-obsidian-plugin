#!/bin/bash
# zarejestruj-vault.sh — dopisuje vault do listy vaultów Obsidiana (obsidian.json).
#
#   zarejestruj-vault.sh --vault <ścieżka> [--na-sucho]
#   zarejestruj-vault.sh --vault <ścieżka> --przywroc [--na-sucho]
#   zarejestruj-vault.sh --vault <ścieżka> --sprawdz
#
# --sprawdz tylko czyta (także przy otwartym Obsidianie): kod 0, gdy obsidian.json zna ten vault, 3, gdy nie
# zna albo pliku nie ma (Obsidian nigdy nie startował na tym koncie), 22 przy nieoczekiwanym kształcie pliku.
# Tego używa silnik w kroku „Your vault” zamiast porównywać napisy (WP-ENABLER-etap2 K-5).
#
# Metoda nieoficjalna (moderate): Obsidian trzyma listę w
# ~/Library/Application Support/obsidian/obsidian.json jako {"vaults":{"<id>":{"path":…,"ts":…}}}.
# Zapis tylko przy zamkniętym Obsidianie (inaczej kod 10), z kopią w ~/modularOS-kopie/obsidian-json-<czas>/,
# zapisem atomowym i sprawdzeniem kształtu przed i po. Nieoczekiwany kształt -> 22 i droga ręczna.
# Brak pliku (Obsidian nigdy nie startował) -> plik powstaje, a kopia zapamiętuje, że go nie było.
# Każda rejestracja zapisuje w swojej kopii plik DODANO (<id>\t<ścieżka>): tylko ten wpis jest „nasz”.
# --przywroc --vault X usuwa z obsidian.json wyłącznie wpisy, które ten skrypt dodał dla X (id i ścieżka
# muszą się zgadzać); vaulty dodane później przez skrypt albo człowieka zostają. Przed zmianą robi kopię
# stanu bieżącego. Jeśli pliku wcześniej nie było i po usunięciu nie zostaje żaden vault, plik trafia do
# kopii (created-later.json, nigdy rm). Ponowne cofnięcie niczego nie zmienia (kod 0).
# Zmienne testowe: MO_OBSIDIAN_DIR (katalog z obsidian.json), MO_KOPIE_DIR.
set -u
TU=$(cd "$(dirname "$0")" && pwd)
. "$TU/lib/wspolne.sh"

VAULT="" PRZYWROC=0 SPRAWDZ=0
while [ $# -gt 0 ]; do
    case "$1" in
        --vault) VAULT=${2:-}; shift 2 ;;
        --przywroc) PRZYWROC=1; shift ;;
        --sprawdz) SPRAWDZ=1; shift ;;
        --na-sucho) MO_NA_SUCHO=1; shift ;;
        -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
        *) mo_die 2 "Unknown option: $1" ;;
    esac
done
mo_guard_base
OBS_DIR=${MO_OBSIDIAN_DIR:-"$HOME/Library/Application Support/obsidian"}
OBS_JSON="$OBS_DIR/obsidian.json"
KOPIE=$(mo_kopie)
mo_guard_path "$OBS_DIR" "$KOPIE"
RECZNIE="Open Obsidian, choose \"Open folder as vault\" and pick the vault folder."

obsidian_dziala() {
    pgrep -x Obsidian >/dev/null 2>&1
}

[ "$SPRAWDZ$PRZYWROC" = 11 ] && mo_die 2 "Use --sprawdz or --przywroc, not both."
if [ "$SPRAWDZ" = 1 ]; then
    [ -n "$VAULT" ] || mo_die 2 "Missing --vault <folder>."
    VAULT=$(mo_abs "$VAULT")
    mo_need_python
    STAN=$("$MO_PY" -I - "$OBS_JSON" "$VAULT" <<'PY'
import json, os, sys
path, vault = sys.argv[1], os.path.realpath(sys.argv[2])
if not os.path.exists(path):
    print("absent"); sys.exit(0)
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(22)
if not isinstance(data, dict) or not isinstance(data.get("vaults"), dict):
    sys.exit(22)
for v in data["vaults"].values():
    if isinstance(v, dict) and isinstance(v.get("path"), str) and os.path.realpath(v["path"]) == vault:
        print("already"); sys.exit(0)
print("no")
PY
)
    KOD=$?
    [ "$KOD" = 22 ] && mo_die 22 "obsidian.json has a shape this script does not know. $RECZNIE"
    [ "$KOD" = 0 ] || mo_die 1 "Could not read obsidian.json."
    case "$STAN" in
        already) mo_say "Obsidian knows the vault $(mo_tilde "$VAULT")."; exit 0 ;;
        absent) mo_say "Obsidian has no list of vaults on this account yet."; exit 3 ;;
        *) mo_say "Obsidian does not know the vault $(mo_tilde "$VAULT") yet."; exit 3 ;;
    esac
fi

if obsidian_dziala; then
    mo_die 10 "Quit Obsidian (Obsidian > Quit Obsidian), then press Fix again."
fi
mo_need_python

[ -n "$VAULT" ] || mo_die 2 "Missing --vault <folder>."
VAULT=$(mo_abs "$VAULT")
mo_guard_path "$VAULT"

if [ "$PRZYWROC" = 1 ]; then
    # Kopie z wpisem dodanym dla tego vaulta i jeszcze niecofniętym (od najstarszej).
    NASZE=$(mo_kopie_lista "$KOPIE/obsidian-json" | while IFS= read -r k; do
        [ -f "$k/DODANO" ] && [ ! -e "$k/COFNIETO" ] && printf '%s\n' "$k"
    done)
    [ -n "$NASZE" ] || { mo_say "Nothing to undo: setup did not add $(mo_tilde "$VAULT") to Obsidian's list."; exit 0; }
    PLAN=$(printf '%s\n' "$NASZE" | "$MO_PY" -I -c '
import json, os, sys
path, vault = sys.argv[1], sys.argv[2]
rv = os.path.realpath(vault)
def same(p):
    return p == vault or os.path.realpath(p) == rv
dirs, ids, brak = [], [], False
for k in sys.stdin.read().splitlines():
    try:
        vid, vp = open(os.path.join(k, "DODANO"), encoding="utf-8").read().rstrip("\n").split("\t", 1)
    except Exception:
        continue
    if not same(vp):
        continue
    dirs.append(k); ids.append(vid)
    brak = brak or os.path.exists(os.path.join(k, "BRAK"))
if not dirs:
    print("none"); sys.exit(0)
remove = []
if os.path.exists(path):
    try:
        data = json.load(open(path, encoding="utf-8"))
    except Exception:
        sys.exit(22)
    if not isinstance(data, dict) or not isinstance(data.get("vaults"), dict):
        sys.exit(22)
    for vid in ids:
        v = data["vaults"].get(vid)
        if isinstance(v, dict) and isinstance(v.get("path"), str) and same(v["path"]):
            remove.append(vid)
print(json.dumps({"dirs": dirs, "remove": remove, "brak": brak}))
' "$OBS_JSON" "$VAULT")
    KOD=$?
    [ "$KOD" = 22 ] && mo_die 22 "obsidian.json has a shape this script does not know, so it was not changed. Remove the vault in Obsidian's vault switcher instead."
    [ "$KOD" = 0 ] || mo_die 1 "Could not read obsidian.json."
    [ "$PLAN" != none ] || { mo_say "Nothing to undo: setup did not add $(mo_tilde "$VAULT") to Obsidian's list."; exit 0; }
    ILE=$(printf '%s' "$PLAN" | "$MO_PY" -I -c 'import json,sys; print(len(json.load(sys.stdin)["remove"]))')
    if [ "$MO_NA_SUCHO" = 1 ]; then
        if [ "$ILE" = 0 ]; then
            mo_say "would change nothing: the entry setup added for $(mo_tilde "$VAULT") is already gone"
        else
            mo_say "would back up obsidian.json to $(mo_tilde "$KOPIE")/obsidian-json-<time>/"
            mo_say "would remove only the entry setup added for $(mo_tilde "$VAULT"); other vaults stay"
        fi
        exit 0
    fi
    if [ "$ILE" != 0 ]; then
        PRZED=$(mo_nowa_kopia "$KOPIE/obsidian-json") || mo_die 20 "Could not create a backup folder in $(mo_tilde "$KOPIE")."
        cp -p "$OBS_JSON" "$PRZED/obsidian.json" || mo_die 20 "Could not back up obsidian.json."
        : > "$PRZED/PRZED-COFNIECIEM"
        printf '%s' "$PLAN" | "$MO_PY" -I -c '
import json, os, sys
path = sys.argv[1]
plan = json.load(sys.stdin)
data = json.load(open(path, encoding="utf-8"))
for vid in plan["remove"]:
    data["vaults"].pop(vid, None)
if plan["brak"] and data == {"vaults": {}}:
    os.replace(path, os.path.join(plan["dirs"][0], "created-later.json"))
    sys.exit(0)
tmp = path + ".tmp.%d" % os.getpid()
with open(tmp, "w", encoding="utf-8") as f:
    f.write(json.dumps(data, separators=(",", ":"), ensure_ascii=False))
with open(tmp, encoding="utf-8") as f:
    json.load(f)
os.replace(tmp, path)
' "$OBS_JSON" || mo_die 20 "Could not write obsidian.json; the backup is in $(mo_tilde "$PRZED")."
    fi
    printf '%s' "$PLAN" | "$MO_PY" -I -c '
import json, os, sys
for k in json.load(sys.stdin)["dirs"]:
    open(os.path.join(k, "COFNIETO"), "w").close()
' || mo_die 20 "Could not mark the backup as undone."
    if [ "$ILE" = 0 ]; then
        mo_say "Nothing to remove: the entry setup added for $(mo_tilde "$VAULT") is already gone."
    else
        mo_say "Removed $(mo_tilde "$VAULT") from Obsidian's list (only the entry setup added; other vaults stay). Your notes are not touched."
    fi
    exit 0
fi

[ -d "$VAULT" ] || mo_die 2 "$(mo_tilde "$VAULT") is not a folder."

# Kształt i decyzja w Pythonie; wynik: "already", "add" albo kod błędu.
sprawdz() {
    "$MO_PY" -I - "$OBS_JSON" "$VAULT" <<'PY'
import json, os, sys
path, vault = sys.argv[1], os.path.realpath(sys.argv[2])
if not os.path.exists(path):
    print("absent"); sys.exit(0)
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(22)
if not isinstance(data, dict) or not isinstance(data.get("vaults"), dict):
    sys.exit(22)
for vid, v in data["vaults"].items():
    if not isinstance(v, dict) or not isinstance(v.get("path"), str):
        sys.exit(22)
    if os.path.realpath(v["path"]) == vault:
        print("already"); sys.exit(0)
print("add")
PY
}

STAN=$(sprawdz)
KOD=$?
if [ "$KOD" = 22 ]; then
    mo_die 22 "obsidian.json has a shape this script does not know, so it was not changed. $RECZNIE"
elif [ "$KOD" != 0 ]; then
    mo_die 1 "Could not read obsidian.json."
fi
if [ "$STAN" = already ]; then
    mo_say "Obsidian already knows this vault: $(mo_tilde "$VAULT")."
    exit 0
fi
if [ "$MO_NA_SUCHO" = 1 ]; then
    mo_say "would back up obsidian.json to $(mo_tilde "$KOPIE")/obsidian-json-<time>/"
    mo_say "would add $(mo_tilde "$VAULT") to $(mo_tilde "$OBS_JSON")"
    exit 0
fi

KOPIA=$(mo_nowa_kopia "$KOPIE/obsidian-json") || mo_die 20 "Could not create a backup folder in $(mo_tilde "$KOPIE")."
if [ "$STAN" = absent ]; then
    : > "$KOPIA/BRAK"
    mkdir -p "$OBS_DIR" || mo_die 20 "Could not create $(mo_tilde "$OBS_DIR")."
else
    cp -p "$OBS_JSON" "$KOPIA/obsidian.json" || mo_die 20 "Could not back up obsidian.json."
fi

# Zapis: nowy wpis na końcu, reszta pliku w tej samej kolejności i tym samym zwartym zapisie co Obsidian.
"$MO_PY" -I - "$OBS_JSON" "$VAULT" "$KOPIA" <<'PY' || mo_die 20 "Could not write obsidian.json; the backup is in place."
import json, os, secrets, sys, time
path, vault, kopia = sys.argv[1], sys.argv[2], sys.argv[3]
data = {"vaults": {}}
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
vid = secrets.token_hex(8)
while vid in data["vaults"]:
    vid = secrets.token_hex(8)
data["vaults"][vid] = {"path": vault, "ts": int(time.time() * 1000)}
# Najpierw znacznik własnego wpisu (cofnięcie usuwa tylko jego), potem zapis pliku.
with open(os.path.join(kopia, "DODANO"), "w", encoding="utf-8") as f:
    f.write("%s\t%s\n" % (vid, vault))
tmp = path + ".tmp.%d" % os.getpid()
with open(tmp, "w", encoding="utf-8") as f:
    f.write(json.dumps(data, separators=(",", ":"), ensure_ascii=False))
with open(tmp, encoding="utf-8") as f:
    json.load(f)
os.replace(tmp, path)
PY

[ "$(sprawdz)" = already ] || mo_die 21 "obsidian.json was written but does not list the vault. $RECZNIE"
mo_say "Obsidian now knows the vault $(mo_tilde "$VAULT"). Backup: $(mo_tilde "$KOPIA")."
exit 0
