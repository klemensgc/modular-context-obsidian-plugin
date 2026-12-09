#!/bin/bash
# zaloz-vault.sh — zakłada vault ze startera MC 2.0 albo dokłada budowniczego do istniejącego vaulta.
#
#   zaloz-vault.sh --cel <ścieżka> --tryb nowy|istniejacy [--nazwa <nazwa>] [--jezyk <język>]
#                  [--wlasciciel <imię>] [--z-pozwoleniami] [--na-sucho]
#
# Tryb `nowy`: cel nie istnieje albo jest pusty; kopiuje starter i budowniczego, podstawia
#   {{VAULT_NAME}}, {{OWNER_NAME}}, {{LANGUAGE}}, robi `git init`, `core.hooksPath .githooks`
#   i pierwszy commit. NIGDY nie dodaje zdalnego repo.
#   Wznawialny: zanim cokolwiek skopiuje, zapisuje w celu znacznik .modularos-setup-incomplete i usuwa
#   go dopiero po pierwszym commicie i sprawdzeniu. Cel ze znacznikiem nie jest „niepusty”, tylko
#   niedokończony: kolejne wywołanie kopiuje starter jeszcze raz, robi commit tylko gdy brak HEAD
#   i kończy. Bez znacznika niepusty cel daje 22 jak dotąd.
# Tryb `istniejacy`: niczego nie nadpisuje; dokłada tylko brakujące pliki `_claude/budowniczy/`,
#   a z `--z-pozwoleniami` także `.claude/settings.json`, jeśli go nie ma. Bez gita.
# Kody: 0 · 1 · 2 (argumenty, root, piaskownica) · 12 (brak Pythona albo gita) · 20 (git zawiódł)
#   · 21 (po założeniu wykrycie złe) · 22 (cel niepusty / nieoczekiwany kształt).
set -u
TU=$(cd "$(dirname "$0")" && pwd)
. "$TU/lib/wspolne.sh"

CEL="" TRYB="" NAZWA="" JEZYK="English" WLASCICIEL="" POZWOLENIA=0
while [ $# -gt 0 ]; do
    case "$1" in
        --cel) CEL=${2:-}; shift 2 ;;
        --tryb) TRYB=${2:-}; shift 2 ;;
        --nazwa) NAZWA=${2:-}; shift 2 ;;
        --jezyk) JEZYK=${2:-}; shift 2 ;;
        --wlasciciel) WLASCICIEL=${2:-}; shift 2 ;;
        --z-pozwoleniami) POZWOLENIA=1; shift ;;
        --na-sucho) MO_NA_SUCHO=1; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) mo_die 2 "Unknown option: $1" ;;
    esac
done
[ -n "$CEL" ] || mo_die 2 "Missing --cel <folder>."
case "$TRYB" in nowy|istniejacy) ;; *) mo_die 2 "--tryb must be nowy or istniejacy." ;; esac
case "$NAZWA$JEZYK$WLASCICIEL" in *"
"*) mo_die 2 "Names cannot contain line breaks." ;; esac

mo_guard_base
CEL=$(mo_abs "$CEL")
mo_guard_path "$CEL"
[ -n "$NAZWA" ] || NAZWA=$(basename "$CEL")
[ -n "$WLASCICIEL" ] || WLASCICIEL="not set yet (the Interview stage asks)"

# Miejsca, w których vault nie może powstać, i miejsca, przed którymi ostrzegamy.
case "$CEL" in
    "$HOME"|/) mo_die 2 "Pick a new folder for the vault, not $(mo_tilde "$CEL") itself." ;;
    "$HOME/Library/Mobile Documents"/*) mo_say "Warning: $(mo_tilde "$CEL") is in iCloud Drive. Syncing a vault there can duplicate notes and git files. ~/Vaults/$NAZWA is safer." ;;
    "$HOME/Library"|"$HOME/Library"/*|"$HOME/.ssh"*|"$HOME/.claude"*|"$HOME/.modular-context"*)
        mo_die 2 "A vault cannot live in $(mo_tilde "$CEL")." ;;
    "$HOME/Desktop"|"$HOME/Desktop"/*|"$HOME/Documents"|"$HOME/Documents"/*)
        mo_say "Warning: $(mo_tilde "$CEL") may be synced to iCloud and macOS asks extra questions for this folder. ~/Vaults/$NAZWA is safer." ;;
esac

STARTER="$TU/starter"
BUDOWNICZY="$TU/budowniczy"
[ -d "$STARTER" ] && [ -d "$BUDOWNICZY" ] || mo_die 1 "The vault starter is missing next to this script."

# Lista plików budowniczego (względnie), bez plików systemowych Findera.
lista_budowniczego() {
    (cd "$BUDOWNICZY" && find . -type f ! -name .DS_Store | sed 's|^\./||' | LC_ALL=C sort)
}

if [ "$TRYB" = istniejacy ]; then
    [ -d "$CEL" ] || mo_die 2 "$(mo_tilde "$CEL") is not a folder. Use --tryb nowy to create a vault."
    dodane=0 zostawione=0
    while IFS= read -r rel; do
        dst="$CEL/_claude/budowniczy/$rel"
        if [ -e "$dst" ] || [ -L "$dst" ]; then
            zostawione=$((zostawione + 1))
            continue
        fi
        if [ "$MO_NA_SUCHO" = 1 ]; then
            mo_say "would add: _claude/budowniczy/$rel"
        else
            mkdir -p "$(dirname "$dst")" && cp -p "$BUDOWNICZY/$rel" "$dst" || mo_die 20 "Could not add _claude/budowniczy/$rel."
        fi
        dodane=$((dodane + 1))
    done <<EOF
$(lista_budowniczego)
EOF
    if [ "$POZWOLENIA" = 1 ]; then
        if [ -e "$CEL/.claude/settings.json" ]; then
            mo_say "Left as it is: .claude/settings.json already exists (the setup step \"Claude Code permissions in your vault\" handles it)."
        elif [ "$MO_NA_SUCHO" = 1 ]; then
            mo_say "would add: .claude/settings.json (cautious permissions)"
        else
            mkdir -p "$CEL/.claude" && cp -p "$STARTER/.claude/settings.json" "$CEL/.claude/settings.json" \
                || mo_die 20 "Could not add .claude/settings.json."
            mo_say "Added .claude/settings.json (cautious permissions)."
        fi
    fi
    if [ "$MO_NA_SUCHO" = 1 ]; then
        mo_say "Dry run: $dodane files would be added to $(mo_tilde "$CEL")/_claude/budowniczy/, $zostawione already there. Nothing changed."
    else
        mo_say "Added $dodane files to $(mo_tilde "$CEL")/_claude/budowniczy/; $zostawione were already there and were not touched."
    fi
    exit 0
fi

# ── tryb nowy ───────────────────────────────────────────────────────────────
ZNACZNIK="$CEL/.modularos-setup-incomplete"
WZNOW=0
if [ -e "$CEL" ]; then
    [ -d "$CEL" ] || mo_die 22 "$(mo_tilde "$CEL") exists and is not a folder. Nothing was changed."
    if [ -f "$ZNACZNIK" ] && [ ! -L "$ZNACZNIK" ]; then
        WZNOW=1
    elif [ -n "$(ls -A "$CEL" 2>/dev/null | grep -v '^\.DS_Store$')" ]; then
        mo_die 22 "$(mo_tilde "$CEL") is not empty. Pick an empty folder, or use the vault you already have. Nothing was changed."
    fi
fi
PLIKI=$( (cd "$STARTER" && find . -type f ! -name .DS_Store | sed 's|^\./||' | LC_ALL=C sort) )
LICZBA=$(printf '%s\n' "$PLIKI" | grep -c .)
if [ "$MO_NA_SUCHO" = 1 ]; then
    if [ "$WZNOW" = 1 ]; then
        mo_say "Dry run: $(mo_tilde "$CEL") holds an unfinished vault from an earlier try; it would be finished (name: $NAZWA, language: $JEZYK):"
    else
        mo_say "Dry run for a new vault in $(mo_tilde "$CEL") (name: $NAZWA, language: $JEZYK):"
    fi
    mo_plan "copy $LICZBA starter files and the vault builder into $(mo_tilde "$CEL")"
    mo_plan "git init"
    mo_plan "git config core.hooksPath .githooks"
    mo_plan "git commit (first commit of the starter; no remote is ever added)"
    mo_say "Nothing changed."
    exit 0
fi

mo_need_python
mo_need_git
[ "$WZNOW" = 1 ] && mo_say "Finishing the unfinished vault in $(mo_tilde "$CEL") from an earlier try."
mkdir -p "$CEL" || mo_die 20 "Could not create $(mo_tilde "$CEL")."
# Znacznik przed pierwszą kopią: przerwany przebieg da się wznowić, a silnik nie uzna vaulta za gotowy.
printf 'modularOS setup started this vault and has not finished it yet. Run the setup step again.\n' > "$ZNACZNIK" \
    || mo_die 20 "Could not write to $(mo_tilde "$CEL")."
(cd "$STARTER" && tar -cf - --exclude .DS_Store .) | (cd "$CEL" && tar -xpf -) || mo_die 20 "Could not copy the starter."
# _private/ jest w .gitignore startera (także w repo z enablerem), więc jego README leży w lib/.
mkdir -p "$CEL/_private" && cp -p "$TU/lib/private-README.md" "$CEL/_private/README.md" \
    || mo_die 20 "Could not create the private folder."
mkdir -p "$CEL/_claude/budowniczy"
(cd "$BUDOWNICZY" && tar -cf - --exclude .DS_Store .) | (cd "$CEL/_claude/budowniczy" && tar -xpf -) || mo_die 20 "Could not copy the vault builder."

# Podstawienie znaczników bez sed (nazwy mogą zawierać dowolne znaki).
"$MO_PY" -I - "$CEL" "$NAZWA" "$WLASCICIEL" "$JEZYK" <<'PY' || mo_die 1 "Could not fill in the vault name."
import os, sys
cel, nazwa, wl, jezyk = sys.argv[1:5]
for root, dirs, files in os.walk(cel):
    dirs[:] = [d for d in dirs if d != ".git"]
    for fn in files:
        if not fn.endswith((".md", ".json", ".yaml")):
            continue
        p = os.path.join(root, fn)
        with open(p, encoding="utf-8") as f:
            s = f.read()
        if "{{" not in s:
            continue
        t = s.replace("{{VAULT_NAME}}", nazwa).replace("{{OWNER_NAME}}", wl).replace("{{LANGUAGE}}", jezyk)
        if t != s:
            with open(p, "w", encoding="utf-8") as f:
                f.write(t)
PY
chmod +x "$CEL/.githooks/pre-commit" "$CEL"/_claude/9-automation/*.py 2>/dev/null

mo_plan "git init"
"$MO_GITBIN" -C "$CEL" init -q || mo_die 20 "git init failed."
"$MO_GITBIN" -C "$CEL" config core.hooksPath .githooks || mo_die 20 "git config failed."

# Jawna lista plików startera i budowniczego (bez `git add -A`).
# Pliki z .gitignore startera (_private/, stan budowniczego) zostają na dysku, ale poza gitem.
STAGE=$( { printf '%s\n' "$PLIKI"; lista_budowniczego | sed 's|^|_claude/budowniczy/|'; } \
    | grep -v -E '^(_private/|_claude/budowniczy/stan/)' )
printf '%s\n' "$STAGE" | (cd "$CEL" && tr '\n' '\0' | xargs -0 "$MO_GITBIN" add --) || mo_die 20 "git add failed."

# Tożsamość tylko dla pierwszego commita, gdy git jej nie zna (świeży Mac); nic nie zapisujemy globalnie.
KTO=()
if [ -z "$("$MO_GITBIN" -C "$CEL" config user.email 2>/dev/null)" ]; then
    KTO_IMIE="Vault owner"
    case "$WLASCICIEL" in "not set yet"*) ;; *) KTO_IMIE=$WLASCICIEL ;; esac
    KTO=(-c "user.name=$KTO_IMIE" -c "user.email=vault@localhost")
fi
if "$MO_GITBIN" -C "$CEL" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    mo_say "The first commit is already there; not committing again."
else
    mo_plan "git commit -m \"Add: vault starter\""
    WIAD=$(printf 'Add: vault starter (modularOS, MC 2.0)\n\nMeta: true\n')
    if ! "$MO_GITBIN" -C "$CEL" ${KTO[@]+"${KTO[@]}"} commit -q -m "$WIAD" >/dev/null; then
        mo_die 20 "The first commit failed; see the message above. Run the setup step again to finish the vault in $(mo_tilde "$CEL")."
    fi
fi

# Wykrycie po fakcie: CLAUDE.md, commit, brak zdalnego repo.
[ -f "$CEL/CLAUDE.md" ] || mo_die 21 "The vault has no CLAUDE.md after setup."
"$MO_GITBIN" -C "$CEL" rev-parse -q --verify HEAD >/dev/null || mo_die 21 "The vault has no first commit."
[ -z "$("$MO_GITBIN" -C "$CEL" remote)" ] || mo_die 21 "The vault has a git remote, which it must never have."
rm -f "$ZNACZNIK" || mo_die 20 "Could not remove the setup marker $(mo_tilde "$ZNACZNIK")."
mo_say "Vault ready in $(mo_tilde "$CEL") ($LICZBA starter files, first commit done, no online copy)."
exit 0
