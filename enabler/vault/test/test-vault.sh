#!/bin/bash
# test-vault.sh — kryteria E3-1…E3-10 z WP-ENABLER.md §9 na atrapach, wyłącznie w /private/tmp.
#
#   bash enabler/vault/test/test-vault.sh            (kod 0 = wszystko PASS)
#
# Nie dotyka prawdziwego vaulta, prawdziwego obsidian.json ani prawdziwej bazy WhatsApp:
# HOME, MO_SETUP_ROOT, MO_SETUP_HOME, MO_OBSIDIAN_DIR i MO_KOPIE_DIR wskazują na /private/tmp/mo-enabler-e3/,
# a MO_SETUP_SANDBOX_ONLY=1 każe skryptom odmówić pracy poza tym katalogiem.
# Opcjonalnie: MO_CZYSTOSC_MAP=<ścieżka do _schemas/map.yaml vaulta wzorcowego> — test czystości
# dobiera wtedy dodatkowe słowa z sekcji osoby-aliasy (bez wypisywania ich na ekran).
set -u
TEST=$(cd "$(dirname "$0")" && pwd)
V=$(cd "$TEST/.." && pwd)
R=/private/tmp/mo-enabler-e3/run-$$
rm -rf "$R"
mkdir -p "$R/home" "$R/root" "$R/kopie" "$R/obsidian"
ORIG_PATH=$PATH

export MO_SETUP_SANDBOX_ONLY=1
export MO_SETUP_ROOT="$R/root"
export HOME="$R/home"
export MO_SETUP_HOME="$R/home/.modular-context/setup"
export MO_OBSIDIAN_DIR="$R/obsidian"
export MO_KOPIE_DIR="$R/kopie"
export MO_SETUP_BIN="$TEST/atrapy/modularos-setup"
export MO_SETUP_NOW="2026-11-15T12:00:00Z"
export MO_PYTHON=${MO_PYTHON:-/usr/bin/python3}
export MO_GIT=${MO_GIT:-/usr/bin/git}
export ATRAPY_LOG="$R/atrapy.log"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export PATH="$TEST/atrapy:/usr/bin:/bin:/usr/sbin:/sbin"
export TMPDIR="$R/tmp/"
mkdir -p "$TMPDIR"
unset FAKE_OBSIDIAN_RUNNING FAKE_ZGODY
cd "$R" || exit 1

PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$*"; }
nok() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }
check() { # check <opis> <polecenie…>
    _o=$1; shift
    if "$@" >/dev/null 2>&1; then ok "$_o"; else nok "$_o"; fi
}
code_is() { # code_is <opis> <oczekiwany kod> <polecenie…>
    _o=$1 _k=$2; shift 2
    "$@" >"$R/last.out" 2>"$R/last.err"
    _r=$?
    if [ "$_r" = "$_k" ]; then ok "$_o (kod $_r)"; else nok "$_o (kod $_r, oczekiwano $_k): $(head -c 300 "$R/last.err")"; fi
}
suma() { # suma kontrolna drzewa (ścieżki + treść), opcjonalnie bez jednego poddrzewa
    (cd "$1" && find . -type f ! -path "./${2:-__brak__}/*" -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 2>/dev/null) | shasum -a 256
}
PY=$MO_PYTHON

echo "== składnia"
for s in "$V"/*.sh "$V"/skan/*.sh "$V"/lib/wspolne.sh "$TEST"/test-vault.sh; do
    check "bash -n $(basename "$s")" /bin/bash -n "$s"
done
for p in "$V"/lib/zgody.py "$V"/skan/whatsapp_extract.py "$V"/starter/_claude/9-automation/*.py; do
    check "py_compile (Python $("$PY" -c 'import sys;print("%d.%d"%sys.version_info[:2])')) $(basename "$p")" \
        "$PY" -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$p"
done

echo "== bezpiecznik piaskownicy"
for s in zaloz-vault.sh zarejestruj-vault.sh wtyczka.sh zgody-do-vaulta.sh skan/inwentarz-plikow.sh; do
    code_is "$s bez MO_SETUP_ROOT -> 2" 2 env MO_SETUP_ROOT= /bin/bash "$V/$s" --vault "$R/x" --cel "$R/x" --tryb nowy
done
code_is "zaloz-vault.sh z HOME poza /private/tmp -> 2" 2 env HOME=/Users/nobody /bin/bash "$V/zaloz-vault.sh" --cel "$R/x" --tryb nowy

echo "== E3-1 zaloz-vault.sh --tryb nowy"
NV="$HOME/Vaults/Test vault"
code_is "na sucho: kod 0" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$NV" --tryb nowy --na-sucho
check "na sucho: nic nie powstało" test ! -e "$NV"
code_is "zakładanie" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$NV" --tryb nowy --nazwa "Test vault" --jezyk Polish --wlasciciel "Alex"
for p in CLAUDE.md .gitignore .githooks/pre-commit .claude/settings.json _decisions-log.md \
         _schemas/core.yaml _schemas/modul.yaml _schemas/osoba.yaml _schemas/deal.yaml _schemas/event.yaml \
         _schemas/spotkanie.yaml _schemas/log.yaml _schemas/sesja.yaml _schemas/map.yaml \
         _claude/9-automation/schema_lint.py _claude/9-automation/freshness.py _claude/9-automation/pre-commit.py \
         _claude/2-templates/project-index.md _claude/2-templates/session-log.md \
         _claude/budowniczy/README.md _claude/budowniczy/01-interview.md _claude/budowniczy/02-files.md \
         _claude/budowniczy/03-mail.md _claude/budowniczy/04-whatsapp.md _claude/budowniczy/05-weave.md \
         _claude/budowniczy/plan.json _transcripts/transcripts_index.md _workspace/_workspace_index.md; do
    check "plik $p" test -f "$NV/$p"
done
for d in osoby _events _sessions _transcripts-backlog _private _claude/1-standards _claude/7-skill-references \
         _claude/budowniczy/stan _transcripts/meetings _transcripts/product _transcripts/clients _transcripts/research \
         _transcripts/strategy _transcripts/personal _transcripts/other; do
    check "katalog $d" test -d "$NV/$d"
done
check "6 agentów" test "$(ls "$NV/.claude/agents" | grep -c '\.md$')" = 6
for c in process-files process-transcripts synthesise reweave decyzja; do check "komenda $c" test -f "$NV/.claude/commands/$c.md"; done
check "podstawiony język" grep -q '^Vault language: Polish\.' "$NV/CLAUDE.md"
check "podstawiona nazwa" grep -q '^# CLAUDE.md — Test vault$' "$NV/CLAUDE.md"
check "zero znaczników {{…}}" test -z "$(grep -rl '{{' "$NV" --exclude-dir=.git)"
check "git: jeden commit" test "$(git -C "$NV" rev-list --count HEAD)" = 1
check "git: hooksPath" test "$(git -C "$NV" config core.hooksPath)" = .githooks
check "git: brak zdalnego repo" test -z "$(git -C "$NV" remote -v)"
check "git: czyste drzewo" test -z "$(git -C "$NV" status --porcelain)"
check "git: _private poza gitem" test -z "$(git -C "$NV" ls-files _private)"
check "_private/README.md na miejscu" test -f "$NV/_private/README.md"
check "git: commit Meta: true" sh -c "git -C '$NV' log -1 --format=%B | grep -q '^Meta: true'"
WROGA='Zażółć "gęślą" $(touch /private/tmp/mo-enabler-e3/PWNED) `x` \ & |'
HV="$HOME/Vaults/Wroga nazwa"
code_is "wroga nazwa i właściciel" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$HV" --tryb nowy --nazwa "$WROGA" --wlasciciel "$WROGA"
check "wroga nazwa: wpisana dosłownie" grep -qF "# CLAUDE.md — $WROGA" "$HV/CLAUDE.md"
check "wroga nazwa: nic się nie wykonało" test ! -e /private/tmp/mo-enabler-e3/PWNED
check "wroga nazwa: autor pierwszego commita" test "$(git -C "$HV" log -1 --format=%an)" = "$WROGA"

echo "== E3-1 wznawianie po częściowej porażce i git bez narzędzi Apple"
mkdir -p "$R/gitfail"
cat > "$R/gitfail/git" <<'EOF'
#!/bin/bash
for a in "$@"; do
    if [ "$a" = commit ] && [ "${FAKE_GIT_COMMIT_FAIL:-0}" = 1 ]; then echo "fatal: simulated commit failure" >&2; exit 128; fi
done
exec /usr/bin/git "$@"
EOF
chmod +x "$R/gitfail/git"
RV="$HOME/Vaults/Resume"
code_is "commit zawodzi -> 20" 20 env MO_GIT="$R/gitfail/git" FAKE_GIT_COMMIT_FAIL=1 /bin/bash "$V/zaloz-vault.sh" --cel "$RV" --tryb nowy
check "po porażce: znacznik niedokończonej instalacji" test -f "$RV/.modularos-setup-incomplete"
check "po porażce: brak HEAD" sh -c "! git -C '$RV' rev-parse -q --verify HEAD"
code_is "drugi przebieg, commit dalej zawodzi -> 20, nie 22" 20 env MO_GIT="$R/gitfail/git" FAKE_GIT_COMMIT_FAIL=1 /bin/bash "$V/zaloz-vault.sh" --cel "$RV" --tryb nowy
code_is "na sucho na niedokończonym: kod 0" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$RV" --tryb nowy --na-sucho
check "na sucho na niedokończonym: zapowiada dokończenie" grep -q 'unfinished vault' "$R/last.out"
code_is "wznowienie kończy vault" 0 env MO_GIT="$R/gitfail/git" /bin/bash "$V/zaloz-vault.sh" --cel "$RV" --tryb nowy --nazwa Resume
check "wznowienie: znacznik usunięty" test ! -e "$RV/.modularos-setup-incomplete"
check "wznowienie: jeden commit" test "$(git -C "$RV" rev-list --count HEAD)" = 1
check "wznowienie: czyste drzewo" test -z "$(git -C "$RV" status --porcelain)"
check "wznowienie: znacznik nigdy w gicie" test -z "$(git -C "$RV" log --all --format= --name-only | grep -F .modularos-setup-incomplete)"
check "wznowienie: zero znaczników {{…}}" test -z "$(grep -rl '{{' "$RV" --exclude-dir=.git)"
check "wznowienie: brak zdalnego repo" test -z "$(git -C "$RV" remote -v)"
code_is "gotowy vault drugi raz -> 22 (niepusty)" 22 /bin/bash "$V/zaloz-vault.sh" --cel "$RV" --tryb nowy
# commit przeszedł, ale przebieg urwał się przed sprzątnięciem znacznika: drugi commit nie powstaje
: > "$RV/.modularos-setup-incomplete"
code_is "znacznik przy istniejącym HEAD: dokończenie bez drugiego commita" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$RV" --tryb nowy --nazwa Resume
check "dalej jeden commit" test "$(git -C "$RV" rev-list --count HEAD)" = 1
check "znacznik usunięty" test ! -e "$RV/.modularos-setup-incomplete"
NG="$HOME/Vaults/NoGit"
code_is "bez MO_GIT i bez narzędzi Apple w MO_SETUP_ROOT: /usr/bin/git nie jest wołany -> 12" 12 env -u MO_GIT /bin/bash "$V/zaloz-vault.sh" --cel "$NG" --tryb nowy
check "bez gita: nic nie powstało" test ! -e "$NG"

echo "== E3-2 lint i świeżość na samym Pythonie z biblioteką standardową"
code_is "schema_lint.py --all" 0 "$PY" -I -S "$NV/_claude/9-automation/schema_lint.py" --all
check "schema_lint.py --all: 0 FAIL, 0 WARN" test ! -s "$R/last.out"
code_is "freshness.py --digest" 0 "$PY" -I -S "$NV/_claude/9-automation/freshness.py" --digest
check "digest ≤ 12 wierszy" test "$(wc -l < "$R/last.out")" -le 12
# lint naprawdę łapie naruszenia (na kopii, żeby nie brudzić vaulta)
LV="$R/lintcheck"; cp -R "$NV" "$LV"
mkdir -p "$LV/1_work" "$LV/osoby"
printf -- '---\ntitle: Bad\ntype: modul\n---\n\n## Stan\n\nSee [[_private/money]].\n' > "$LV/1_work/bad.md"
printf -- '---\ntitle: Pat\ntype: osoba\nrelacja: kontakt\nstatus: draft\n---\n\nPhone +48 600 111 222.\n' > "$LV/osoby/pat.md"
code_is "lint: brak status, link do _private, telefon w karcie -> FAIL" 1 "$PY" -I -S "$LV/_claude/9-automation/schema_lint.py" "$LV/1_work/bad.md" "$LV/osoby/pat.md"
check "lint: trzy klasy naruszeń" test "$(grep -c FAIL "$R/last.out")" -ge 4
printf -- '---\ntitle: Work\ntype: modul\nstatus: draft\nzrodlo: interview\n---\n\n## Stan\n\nFine.\n' > "$LV/1_work/1_work_index.md"
code_is "lint: poprawny indeks projektu" 0 "$PY" -I -S "$LV/_claude/9-automation/schema_lint.py" "$LV/1_work/1_work_index.md"
(cd "$LV" && git add -- 1_work/1_work_index.md && git -c user.name=t -c user.email=t@localhost commit -q -m "Add: work") >/dev/null 2>&1
check "pre-commit: stamp projekt: work" grep -q '^projekt: work$' "$LV/1_work/1_work_index.md"
check "pre-commit: stamp updated:" grep -q '^updated: 20' "$LV/1_work/1_work_index.md"

echo "== E3-3 czystość startera"
# Słowa ogólne tutaj; nazwy firmowe i projektów z prywatnego slowa-firmowe.txt obok (nie wychodzi w eksporcie
# publicznym, więc tam test sprawdza tylko słowa ogólne).
SLOWA='receptionos|moduleone|klemensgc|/Users/|Desktop/'
SLOWA_PLIK="$TEST/slowa-firmowe.txt"
if [ -f "$SLOWA_PLIK" ]; then
    SLOWA="$SLOWA|$(grep -v '^#' "$SLOWA_PLIK" | grep -v '^$' | paste -sd'|' -)"
fi
check "zero słów firmowych w starter/ i budowniczy/" test -z "$(grep -rliE "$SLOWA" "$V/starter" "$V/budowniczy")"
check "zero słów firmowych w założonym vaulcie" test -z "$(grep -rliE "$SLOWA" "$NV" --exclude-dir=.git)"
check "zero 4-sessions" test -z "$(grep -rl '4-sessions' "$V/starter" "$V/budowniczy")"
for d in osoby _events _sessions; do
    check "$d/ pusty (tylko .gitkeep)" test "$(ls -A "$V/starter/$d")" = .gitkeep
done
if [ -n "${MO_CZYSTOSC_MAP:-}" ] && [ -f "$MO_CZYSTOSC_MAP" ]; then
    "$PY" -I - "$MO_CZYSTOSC_MAP" "$V/starter" "$V/budowniczy" > "$R/czystosc.out" <<'PY'
import os, re, sys
src, roots = sys.argv[1], sys.argv[2:]
text = open(src, encoding="utf-8").read()
tokens = set()
for slug in re.findall(r"osoby/([a-z0-9-]+)", text):
    for part in slug.split("-"):
        if len(part) >= 5:
            tokens.add(part)
hits = 0
for root in roots:
    for cur, dirs, files in os.walk(root):
        for fn in files:
            try:
                body = open(os.path.join(cur, fn), encoding="utf-8", errors="ignore").read().lower()
            except OSError:
                continue
            for i, t in enumerate(sorted(tokens)):
                if re.search(r"\b%s\b" % re.escape(t), body):
                    hits += 1
                    print("hit: %s (token #%d)" % (os.path.relpath(os.path.join(cur, fn), root), i))
print("tokens=%d hits=%d" % (len(tokens), hits))
sys.exit(1 if hits else 0)
PY
    if [ $? = 0 ]; then ok "zero nazw osób z vaulta wzorcowego ($(tail -1 "$R/czystosc.out"))"; else nok "nazwy osób w starterze: $(cat "$R/czystosc.out")"; fi
else
    echo "(pominięto: MO_CZYSTOSC_MAP nie ustawione)"
fi

echo "== E3-4 tryb nowy na niepustym celu, tryb istniejacy"
EV="$HOME/Notes"; mkdir -p "$EV/.obsidian" "$EV/Projects" "$EV/_claude/budowniczy"
printf 'my notes\n' > "$EV/Projects/plan.md"
printf 'my own CLAUDE\n' > "$EV/CLAUDE.md"
printf 'my own builder readme\n' > "$EV/_claude/budowniczy/README.md"
printf '{"x":1}\n' > "$EV/.obsidian/app.json"
PRZED=$(suma "$EV")
code_is "nowy na niepustym -> 22" 22 /bin/bash "$V/zaloz-vault.sh" --cel "$EV" --tryb nowy
check "nowy na niepustym: bez zmian" test "$(suma "$EV")" = "$PRZED"
PRZED_BEZ=$(suma "$EV" _claude/budowniczy)
README_PRZED=$(shasum -a 256 < "$EV/_claude/budowniczy/README.md")
code_is "istniejacy na sucho" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$EV" --tryb istniejacy --na-sucho
check "istniejacy na sucho: bez zmian" test "$(suma "$EV")" = "$PRZED"
code_is "istniejacy" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$EV" --tryb istniejacy
check "istniejacy: poza _claude/budowniczy bez zmian" test "$(suma "$EV" _claude/budowniczy)" = "$PRZED_BEZ"
check "istniejacy: własny README nietknięty" test "$(shasum -a 256 < "$EV/_claude/budowniczy/README.md")" = "$README_PRZED"
check "istniejacy: dołożony plan.json" test -f "$EV/_claude/budowniczy/plan.json"
check "istniejacy: bez gita" test ! -e "$EV/.git"
code_is "istniejacy drugi raz" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$EV" --tryb istniejacy
check "istniejacy drugi raz: 0 dodanych" grep -q '^Added 0 files' "$R/last.out"
code_is "istniejacy z pozwoleniami" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$EV" --tryb istniejacy --z-pozwoleniami
check "istniejacy z pozwoleniami: settings.json dodany" cmp -s "$EV/.claude/settings.json" "$V/starter/.claude/settings.json"
printf '{"mine":true}\n' > "$EV/.claude/settings.json"
code_is "istniejacy z pozwoleniami, plik już jest" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$EV" --tryb istniejacy --z-pozwoleniami
check "istniejacy: cudzy settings.json nietknięty" grep -q mine "$EV/.claude/settings.json"
code_is "cel w ~/Library -> 2" 2 /bin/bash "$V/zaloz-vault.sh" --cel "$HOME/Library/V" --tryb nowy
code_is "cel = HOME -> 2" 2 /bin/bash "$V/zaloz-vault.sh" --cel "$HOME" --tryb nowy
mkdir -p "$HOME/Documents"
code_is "cel w Dokumentach: ostrzeżenie, ale zakłada" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$HOME/Documents/V2" --tryb nowy
check "ostrzeżenie o Dokumentach" grep -q '^Warning:' "$R/last.out"

echo "== E3-5 zarejestruj-vault.sh"
OJ="$MO_OBSIDIAN_DIR/obsidian.json"
cp "$TEST/fikstury/obsidian.json" "$OJ"
ORYG=$(shasum -a 256 < "$OJ")
code_is "Obsidian działa -> 10" 10 env FAKE_OBSIDIAN_RUNNING=1 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV"
check "Obsidian działa: plik bez zmian" test "$(shasum -a 256 < "$OJ")" = "$ORYG"
code_is "na sucho" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --na-sucho
check "na sucho: plik bez zmian" test "$(shasum -a 256 < "$OJ")" = "$ORYG"
code_is "rejestracja" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV"
"$PY" -I - "$TEST/fikstury/obsidian.json" "$OJ" "$NV" <<'PY' > "$R/rej.out" 2>&1
import json, sys
a = json.load(open(sys.argv[1], encoding="utf-8")); b = json.load(open(sys.argv[2], encoding="utf-8"))
raw_a = open(sys.argv[1], encoding="utf-8").read(); raw_b = open(sys.argv[2], encoding="utf-8").read()
assert set(a["vaults"]) < set(b["vaults"]), "old ids kept"
for k, v in a["vaults"].items():
    assert b["vaults"][k] == v, "entry %s changed" % k
    frag = json.dumps({k: v}, separators=(",", ":"), ensure_ascii=False)[1:-1]
    assert frag in raw_a and frag in raw_b, "bytes of entry %s changed" % k
new = [v for k, v in b["vaults"].items() if k not in a["vaults"]]
assert len(new) == 1 and new[0]["path"] == sys.argv[3] and isinstance(new[0]["ts"], int)
assert b["frame"] == "native" and list(b)[:2] == ["vaults", "frame"]
print("ok")
PY
check "wpis dodany, pozostałe vaulty bajt w bajt, reszta pliku zachowana" grep -qx ok "$R/rej.out"
KOPIA=$(ls -d "$MO_KOPIE_DIR"/obsidian-json-* | tail -1)
check "kopia utworzona i równa oryginałowi" test "$(shasum -a 256 < "$KOPIA/obsidian.json")" = "$ORYG"
code_is "druga rejestracja = już jest" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV"
check "druga rejestracja: bez nowej kopii" test "$(ls -d "$MO_KOPIE_DIR"/obsidian-json-* | wc -l | tr -d ' ')" = 1
code_is "--przywroc bez --vault -> 2" 2 /bin/bash "$V/zarejestruj-vault.sh" --przywroc
code_is "--przywroc przy działającym Obsidianie -> 10" 10 env FAKE_OBSIDIAN_RUNNING=1 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --przywroc
code_is "--przywroc na sucho" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --przywroc --na-sucho
check "--przywroc na sucho: plik bez zmian" grep -qF "$NV" "$OJ"
code_is "--przywroc" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --przywroc
check "--przywroc: oryginał bajt w bajt" test "$(shasum -a 256 < "$OJ")" = "$ORYG"
code_is "--przywroc drugi raz: nic do cofnięcia" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --przywroc
check "--przywroc drugi raz: plik bez zmian" test "$(shasum -a 256 < "$OJ")" = "$ORYG"

# Scenariusz weryfikatora: old -> rejestracja B -> rejestracja C -> człowiek dodaje D -> cofnięcie B.
mkdir -p "$HOME/Vaults/B" "$HOME/Vaults/C"
printf '{"vaults":{"0000000000000001":{"path":"/Volumes/old","ts":1}}}' > "$OJ"
rm -rf "$MO_KOPIE_DIR"/obsidian-json-*
code_is "rejestracja B" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$HOME/Vaults/B"
code_is "rejestracja C" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$HOME/Vaults/C"
"$PY" -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["vaults"]["00000000000000dd"]={"path":"/Volumes/D","ts":4}; open(p,"w").write(json.dumps(d,separators=(",",":")))' "$OJ"
lista_vaultow() { "$PY" -I -c 'import json,sys; print(",".join(sorted(v["path"].rsplit("/",1)[-1] for v in json.load(open(sys.argv[1]))["vaults"].values())))' "$OJ"; }
code_is "cofnięcie B" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$HOME/Vaults/B" --przywroc
check "cofnięcie B: zostają old, C i D ($(lista_vaultow))" test "$(lista_vaultow)" = "C,D,old"
check "cofnięcie B: kopia stanu sprzed cofnięcia" sh -c "ls '$MO_KOPIE_DIR'/obsidian-json-*/PRZED-COFNIECIEM"
code_is "cofnięcie B drugi raz" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$HOME/Vaults/B" --przywroc
check "cofnięcie B drugi raz: bez zmian ($(lista_vaultow))" test "$(lista_vaultow)" = "C,D,old"
code_is "cofnięcie C" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$HOME/Vaults/C" --przywroc
check "cofnięcie C: zostają old i D ($(lista_vaultow))" test "$(lista_vaultow)" = "D,old"
# człowiek sam dodał vault C w Obsidianie (inny id): to nie nasz wpis, cofnięcie go nie rusza
code_is "rejestracja C ponownie" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$HOME/Vaults/C"
"$PY" -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); [d["vaults"].pop(k) for k in [k for k,v in d["vaults"].items() if v["path"].endswith("/C")]]; d["vaults"]["00000000000000cc"]={"path":sys.argv[2],"ts":5}; open(p,"w").write(json.dumps(d,separators=(",",":")))' "$OJ" "$HOME/Vaults/C"
code_is "cofnięcie C, gdy wpis C dodał człowiek" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$HOME/Vaults/C" --przywroc
check "wpis człowieka zostaje ($(lista_vaultow))" test "$(lista_vaultow)" = "C,D,old"
# kolejność kopii: dopisek -10 jest po -9 (liczbowo, nie leksykalnie); cudza baza nie pasuje
KL="$R/kolejnosc"; mkdir -p "$KL/x-20261115-120000" "$KL/x-20261115-120000-9" "$KL/x-20261115-120000-10" "$KL/x-20261114-235959-12" "$KL/x-inny-20261116-000000"
KOL=$(/bin/bash -c '. "$1/lib/wspolne.sh"; mo_kopie_lista "$2/x" | sed "s|.*/||" | tr "\n" " "; echo; mo_ostatnia_kopia "$2/x"' _ "$V" "$KL")
check "kopie po kolei, -10 po -9, cudza baza pominięta ($(printf '%s' "$KOL" | head -1))" test "$(printf '%s\n' "$KOL" | head -1)" = "x-20261114-235959-12 x-20261115-120000 x-20261115-120000-9 x-20261115-120000-10 "
check "najnowsza kopia = -10" test "$(printf '%s\n' "$KOL" | tail -1)" = "$KL/x-20261115-120000-10"
cp "$TEST/fikstury/obsidian.json" "$OJ"
printf '{"vaults":[]}' > "$OJ"; ZLY=$(shasum -a 256 < "$OJ")
code_is "zły kształt -> 22" 22 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV"
check "zły kształt: bez zmian" test "$(shasum -a 256 < "$OJ")" = "$ZLY"
printf 'not json' > "$OJ"
code_is "nie-JSON -> 22" 22 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV"
rm -f "$OJ"; rm -rf "$MO_KOPIE_DIR"/obsidian-json-*
code_is "brak obsidian.json: plik powstaje" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV"
check "brak obsidian.json: znacznik BRAK w kopii" sh -c "ls '$MO_KOPIE_DIR'/obsidian-json-*/BRAK"
code_is "--przywroc po BRAK" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --przywroc
check "--przywroc po BRAK: plik odsunięty, nie usunięty" sh -c "test ! -e '$OJ' && ls '$MO_KOPIE_DIR'/obsidian-json-*/created-later.json"

echo "== E3-6 wtyczka.sh"
W1="$TEST/fikstury/wtyczka-v1" W2="$TEST/fikstury/wtyczka-v2"
WV="$HOME/Vaults/PluginVault"; PD="$WV/.obsidian/plugins/modular-context"
mkdir -p "$PD"
printf '["calendar","dataview"]' > "$WV/.obsidian/community-plugins.json"
printf '{"secret-ish":"encrypted-account-data"}' > "$PD/data.json"
printf 'old main\n' > "$PD/main.js"
DATA=$(shasum -a 256 < "$PD/data.json")
code_is "na sucho" 0 /bin/bash "$V/wtyczka.sh" --vault "$WV" --zrodlo "$W1" --na-sucho
check "na sucho: bez zmian" grep -q 'old main' "$PD/main.js"
code_is "pierwsza instalacja" 0 /bin/bash "$V/wtyczka.sh" --vault "$WV" --zrodlo "$W1"
for f in main.js styles.css manifest.json mcp-server.js; do check "plik $f = źródło v1" cmp -s "$W1/$f" "$PD/$f"; done
check "data.json bajt w bajt" test "$(shasum -a 256 < "$PD/data.json")" = "$DATA"
check "lista wtyczek: inne zachowane, kolejność, nowy na końcu" \
    "$PY" -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))==["calendar","dataview","modular-context"] else 1)' "$WV/.obsidian/community-plugins.json"
check "kopia poza vaultem (stary main.js + data.json)" sh -c "grep -q 'old main' '$MO_KOPIE_DIR'/wtyczka-PluginVault-*/main.js && ls '$MO_KOPIE_DIR'/wtyczka-PluginVault-*/data.json"
check "kopia nie w vaulcie" test -z "$(find "$WV" -path '*wtyczka-*')"
code_is "druga instalacja (v2)" 0 /bin/bash "$V/wtyczka.sh" --vault "$WV" --zrodlo "$W2"
check "druga instalacja: druga kopia" test "$(ls -d "$MO_KOPIE_DIR"/wtyczka-PluginVault-* | wc -l | tr -d ' ')" = 2
check "druga instalacja: pliki v2" cmp -s "$W2/main.js" "$PD/main.js"
check "druga instalacja: jeden wpis na liście" test "$(grep -o modular-context "$WV/.obsidian/community-plugins.json" | wc -l | tr -d ' ')" = 1
# człowiek włącza w Obsidianie kolejną wtyczkę po instalacji: cofnięcie nie może jej wyłączyć
"$PY" -I -c 'import json,sys; p=sys.argv[1]; l=json.load(open(p)); l.append("kanban"); open(p,"w").write(json.dumps(l))' "$WV/.obsidian/community-plugins.json"
wlista() { "$PY" -I -c 'import json,sys; print(",".join(json.load(open(sys.argv[1]))))' "$1/.obsidian/community-plugins.json"; }
code_is "--przywroc na sucho" 0 /bin/bash "$V/wtyczka.sh" --vault "$WV" --przywroc --na-sucho
check "--przywroc na sucho: pliki v2" cmp -s "$W2/main.js" "$PD/main.js"
code_is "--przywroc" 0 /bin/bash "$V/wtyczka.sh" --vault "$WV" --przywroc
for f in main.js styles.css manifest.json mcp-server.js; do check "--przywroc: $f = v1" cmp -s "$W1/$f" "$PD/$f"; done
check "--przywroc: data.json bajt w bajt" test "$(shasum -a 256 < "$PD/data.json")" = "$DATA"
check "--przywroc: lista wtyczek bez zmian, kanban zostaje ($(wlista "$WV"))" test "$(wlista "$WV")" = "calendar,dataview,modular-context,kanban"
PRZEDC=""
for k in "$MO_KOPIE_DIR"/wtyczka-PluginVault-*; do [ -f "$k/PRZED-COFNIECIEM" ] && PRZEDC=$k; done
check "--przywroc: kopia stanu sprzed cofnięcia (v2)" cmp -s "$W2/main.js" "$PRZEDC/main.js"
code_is "--przywroc drugi raz (cofa pierwszą instalację)" 0 /bin/bash "$V/wtyczka.sh" --vault "$WV" --przywroc
check "drugie cofnięcie: stary main.js" grep -q 'old main' "$PD/main.js"
check "drugie cofnięcie: data.json bajt w bajt" test "$(shasum -a 256 < "$PD/data.json")" = "$DATA"
check "drugie cofnięcie: zniknął tylko nasz wpis ($(wlista "$WV"))" test "$(wlista "$WV")" = "calendar,dataview,kanban"
code_is "--przywroc trzeci raz: nic do cofnięcia" 0 /bin/bash "$V/wtyczka.sh" --vault "$WV" --przywroc
check "trzecie cofnięcie: bez zmian" sh -c "grep -q 'old main' '$PD/main.js'"
check "trzecie cofnięcie: lista bez zmian" test "$(wlista "$WV")" = "calendar,dataview,kanban"
# dwa vaulty o tej samej nazwie: kopie się nie mieszają
SA="$HOME/A/Same" SB="$HOME/B/Same"; mkdir -p "$SA" "$SB"
code_is "Same (A): instalacja v1" 0 /bin/bash "$V/wtyczka.sh" --vault "$SA" --zrodlo "$W1"
code_is "Same (B): instalacja v1" 0 /bin/bash "$V/wtyczka.sh" --vault "$SB" --zrodlo "$W1"
code_is "Same (B): instalacja v2" 0 /bin/bash "$V/wtyczka.sh" --vault "$SB" --zrodlo "$W2"
code_is "Same (A): --przywroc" 0 /bin/bash "$V/wtyczka.sh" --vault "$SA" --przywroc
check "Same (A): wtyczka odsunięta (przed instalacją jej nie było)" test ! -e "$SA/.obsidian/plugins/modular-context"
check "Same (B): nietknięty, dalej v2" cmp -s "$W2/main.js" "$SB/.obsidian/plugins/modular-context/main.js"
code_is "Same (B): --przywroc" 0 /bin/bash "$V/wtyczka.sh" --vault "$SB" --przywroc
check "Same (B): wraca v1 z własnej kopii" cmp -s "$W1/main.js" "$SB/.obsidian/plugins/modular-context/main.js"
mkdir -p "$R/zle"; cp "$W1"/main.js "$W1"/styles.css "$W1"/manifest.json "$R/zle/"
code_is "źródło bez mcp-server.js -> 22" 22 /bin/bash "$V/wtyczka.sh" --vault "$WV" --zrodlo "$R/zle"
printf '{"plugins":1}' > "$R/lista-zla.json"; cp "$WV/.obsidian/community-plugins.json" "$R/lista-dobra.json"
cp "$R/lista-zla.json" "$WV/.obsidian/community-plugins.json"
code_is "lista wtyczek o złym kształcie -> 22" 22 /bin/bash "$V/wtyczka.sh" --vault "$WV" --zrodlo "$W1"
cp "$R/lista-dobra.json" "$WV/.obsidian/community-plugins.json"
FV="$HOME/Vaults/Fresh"; mkdir -p "$FV"
code_is "świeży vault bez .obsidian" 0 /bin/bash "$V/wtyczka.sh" --vault "$FV" --zrodlo "$W1"
check "świeży vault: lista = [modular-context]" \
    "$PY" -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))==["modular-context"] else 1)' "$FV/.obsidian/community-plugins.json"
code_is "świeży vault: --przywroc" 0 /bin/bash "$V/wtyczka.sh" --vault "$FV" --przywroc
check "świeży vault: folder wtyczki odsunięty do kopii" sh -c "test ! -e '$FV/.obsidian/plugins/modular-context' && ls -d '$MO_KOPIE_DIR'/wtyczka-Fresh-*/installed-later"
check "świeży vault: wpis usunięty" \
    "$PY" -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))==[] else 1)' "$FV/.obsidian/community-plugins.json"
# Never a downgrade: a newer plugin in the vault (e.g. from BRAT) stays; the same version only gets missing files.
NWV="$HOME/Vaults/Newer"; NWD="$NWV/.obsidian/plugins/modular-context"; mkdir -p "$NWV"
code_is "nowsza: instalacja v2 (2.4.2)" 0 /bin/bash "$V/wtyczka.sh" --vault "$NWV" --zrodlo "$W2"
printf 'brat main\n' > "$NWD/main.js"
NKOP=$(ls -d "$MO_KOPIE_DIR"/wtyczka-Newer-* | wc -l | tr -d ' ')
code_is "nowsza w vaulcie (2.4.2) i źródło v1 (2.4.1): kod 0" 0 /bin/bash "$V/wtyczka.sh" --vault "$NWV" --zrodlo "$W1"
check "nowsza w vaulcie: main.js nietknięty" grep -q 'brat main' "$NWD/main.js"
check "nowsza w vaulcie: manifest dalej 2.4.2" cmp -s "$W2/manifest.json" "$NWD/manifest.json"
check "nowsza w vaulcie: zdanie" sh -c "cat '$R/last.out' '$R/last.err' | grep -q 'is newer than this copy (2.4.1)'"
check "nowsza w vaulcie, wpis na liście: bez nowej kopii" test "$(ls -d "$MO_KOPIE_DIR"/wtyczka-Newer-* | wc -l | tr -d ' ')" = "$NKOP"
rm -f "$NWD/mcp-server.js"
code_is "ta sama wersja (2.4.2) bez mcp-server.js" 0 /bin/bash "$V/wtyczka.sh" --vault "$NWV" --zrodlo "$W2"
check "ta sama wersja: brakujący mcp-server.js dołożony" cmp -s "$W2/mcp-server.js" "$NWD/mcp-server.js"
check "ta sama wersja: main.js nietknięty" grep -q 'brat main' "$NWD/main.js"
printf '{"id":"modular-context","version":"2.4.0"}\n' > "$NWD/manifest.json"
code_is "starsza w vaulcie (2.4.0) i źródło 2.4.2: podmiana" 0 /bin/bash "$V/wtyczka.sh" --vault "$NWV" --zrodlo "$W2"
for f in main.js styles.css manifest.json mcp-server.js; do check "starsza: $f = źródło v2" cmp -s "$W2/$f" "$NWD/$f"; done
PV="$HOME/Vaults/ViaPackage"; mkdir -p "$PV"
code_is "--przez-pakiet (atrapa skryptu pakietu)" 0 env FAKE_WTYCZKA="$W2" /bin/bash "$V/wtyczka.sh" --vault "$PV" --przez-pakiet "$TEST/atrapy/zainstaluj-wtyczke.sh"
check "--przez-pakiet: skrypt pakietu dostał vault" grep -q "zainstaluj-wtyczke.sh $PV" "$ATRAPY_LOG"
check "--przez-pakiet: wpis na liście" grep -q modular-context "$PV/.obsidian/community-plugins.json"

echo "== E3-7 zgody-do-vaulta.sh"
mkdir -p "$HOME/Docs/Projects" "$HOME/Docs/Notes" "$HOME/Library/Secret"
cat > "$R/zgody-1.ndjson" <<EOF
{"v":1,"ev":"consent","id":"t.tools","group":"tech","title":"Install developer tools","body":"…","unlocks":["clt"],"on":true,"default":true,"available":true,"at":"2026-11-15T11:00:00Z","source":"bootstrap","scope":[]}
{"v":1,"ev":"consent","id":"t.obsidian","group":"tech","title":"Set up Obsidian and my vault","body":"…","unlocks":["obsidian"],"on":true,"default":true,"available":true,"at":"2026-11-15T11:00:00Z","source":"app","scope":[]}
{"v":1,"ev":"consent","id":"d.files","group":"data","title":"Folders I choose","body":"…","unlocks":[],"on":true,"default":false,"available":true,"at":"2026-11-15T11:30:00Z","source":"app","scope":["~/Docs/Projects","$HOME/Docs/Notes"]}
{"v":1,"ev":"consent","id":"d.gmail","group":"data","title":"Gmail","body":"…","unlocks":["gmail"],"on":true,"default":false,"available":true,"at":"2026-11-15T11:31:00Z","source":"app","scope":[]}
{"v":1,"ev":"consent","id":"d.calendar","group":"data","title":"Google Calendar","body":"…","unlocks":["calendar"],"on":false,"default":false,"available":true,"at":"","source":"","scope":[]}
{"v":1,"ev":"consent","id":"d.whatsapp","group":"data","title":"WhatsApp","body":"…","unlocks":["fda"],"on":false,"default":false,"available":true,"at":"","source":"","scope":[]}
{"v":1,"ev":"consent","id":"d.imessage","group":"data","title":"iMessage","body":"…","unlocks":[],"on":false,"default":false,"available":false,"at":"","source":"","scope":[]}
EOF
export FAKE_ZGODY="$R/zgody-1.ndjson"
code_is "na sucho" 0 /bin/bash "$V/zgody-do-vaulta.sh" --vault "$NV" --na-sucho
check "na sucho: nic nie zapisano" test ! -e "$NV/_claude/zgody.md"
code_is "zapis" 0 /bin/bash "$V/zgody-do-vaulta.sh" --vault "$NV"
ZMD="$NV/_claude/zgody.md" ZJS="$NV/.claude/settings.local.json"
check "zgody.md: Folders ON z dwoma folderami" grep -q '| Folders I choose | `d.files` | ON | 2026-11-15 | `~/Docs/Projects`, `~/Docs/Notes` |' "$ZMD"
check "zgody.md: Gmail ON" grep -q '| Gmail | `d.gmail` | ON |' "$ZMD"
check "zgody.md: Calendar OFF" grep -q '| Google Calendar | `d.calendar` | OFF |' "$ZMD"
check "zgody.md: WhatsApp OFF" grep -q '| WhatsApp | `d.whatsapp` | OFF |' "$ZMD"
check "zgody.md: iMessage niedostępne" grep -q '| iMessage | `d.imessage` | not available |' "$ZMD"
check "zgody.md: folder skanu" grep -q '^Scan folder: `~/.modular-context/setup/scan`$' "$ZMD"
check "settings.local.json: poprawny JSON (plutil)" plutil -convert xml1 -o /dev/null "$ZJS"
"$PY" -I - "$ZJS" "$HOME" "$MO_SETUP_HOME/scan" <<'PY' > "$R/zjs.out" 2>&1
import json, os, sys
s = json.load(open(sys.argv[1])); home = os.path.realpath(sys.argv[2]); scan = sys.argv[3]
d = s["permissions"]["additionalDirectories"]
want = [os.path.join(home, "Docs/Projects"), os.path.join(home, "Docs/Notes"), scan]
assert d == want, d
assert s["permissions"]["deny"] == ["Edit(/%s/**)" % p for p in want], s["permissions"]["deny"]
assert all(r.startswith("Edit(//") for r in s["permissions"]["deny"])
print("ok")
PY
check "settings.local.json: foldery + skan, zakaz edycji każdego" grep -qx ok "$R/zjs.out"
check "zgody.md poza gitem" test -z "$(git -C "$NV" status --porcelain)"
code_is "drugi zapis (własne pliki) -> 0" 0 /bin/bash "$V/zgody-do-vaulta.sh" --vault "$NV"
cp "$ZMD" "$R/zmd.kopia"; cp "$ZJS" "$R/zjs.kopia"
for zly in '~/Library/Secret' "$HOME" "$NV" "$HOME/Vaults" '/private/tmp' '~/nie-ma-takiego'; do
    sed "s|\"scope\":\[\"~/Docs/Projects\",\"$HOME/Docs/Notes\"\]|\"scope\":[\"$zly\"]|" "$R/zgody-1.ndjson" > "$R/zgody-zle.ndjson"
    code_is "folder $zly odrzucony -> 22" 22 env FAKE_ZGODY="$R/zgody-zle.ndjson" /bin/bash "$V/zgody-do-vaulta.sh" --vault "$NV"
done
check "po odrzuceniach: pliki bez zmian" sh -c "cmp -s '$ZMD' '$R/zmd.kopia' && cmp -s '$ZJS' '$R/zjs.kopia'"
printf '{"permissions":{"allow":["Bash(*)"]}}\n' > "$ZJS"
code_is "ręcznie zmieniony settings.local.json -> 22" 22 /bin/bash "$V/zgody-do-vaulta.sh" --vault "$NV"
check "ręcznie zmieniony: nietknięty" grep -q 'Bash(\*)' "$ZJS"
cp "$R/zjs.kopia" "$ZJS"
code_is "silnika brak -> 12" 12 env MO_SETUP_BIN="$R/nie-ma-silnika" /bin/bash "$V/zgody-do-vaulta.sh" --vault "$NV"

echo "== E3-8 inwentarz-plikow.sh"
T="$HOME/Docs/Projects"
mkdir -p "$T/sub/.secret" "$T/node_modules/pkg" "$T/.git" "$T/Library" "$T/deep/er"
for f in a.pdf b.txt c.md d.csv e.docx f.rtf g.doc; do printf 'content %s\n' "$f" > "$T/$f"; done
for f in h.pptx i.xlsx j.png k.zip; do printf 'x\n' > "$T/$f"; done
for f in .hidden.txt .env .env.local key.pem cert.p12 cert.pfx server.key id_rsa id_ed25519.pub vault.kdbx \
         login.keychain-db passwords.csv "1Password Export.1pux" bitwarden_export.json; do printf 'x\n' > "$T/$f"; done
printf 'notes\ntoken ghp_ABCDEFGHIJKLMNOPQRSTUVWX123456\n' > "$T/token.txt"
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n' > "$T/deep/er/notes.md"
printf 'Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345\n' > "$T/deep/headers.txt"
dd if=/dev/zero of="$T/big.txt" bs=1048576 count=6 2>/dev/null
printf 'x\n' > "$T/node_modules/pkg/readme.md"; printf 'x\n' > "$T/.git/config.md"
printf 'x\n' > "$T/Library/y.md"; printf 'x\n' > "$T/sub/.secret/z.md"; printf 'ok\n' > "$T/sub/kept.md"
ln -s "$HOME/Library/Secret" "$T/link-out"; printf 'secret\n' > "$HOME/Library/Secret/s.md"
ln -s "$HOME/Library/Secret/s.md" "$T/s-link.md"
mkdir -p "$HOME/Docs/Notes"; i=0; while [ $i -lt 310 ]; do printf 'n\n' > "$HOME/Docs/Notes/n$i.md"; touch -t 2026$(printf '%02d' $((i % 12 + 1)))01$(printf '%02d' $((i % 24)))00 "$HOME/Docs/Notes/n$i.md"; i=$((i + 1)); done
code_is "inwentarz" 0 /bin/bash "$V/skan/inwentarz-plikow.sh" --vault "$NV"
SC="$MO_SETUP_HOME/scan"
MAN="$SC/files.manifest.tsv"
check "katalog skanu 0700" test "$(stat -f %Lp "$SC")" = 700
check "manifest 0600" test "$(stat -f %Lp "$MAN")" = 600
check "limit 300" test "$(grep -vc '^#' "$MAN")" = 300
check "over-limit policzone" grep -q "^over-limit	" "$SC/files.summary.tsv"
code_is "inwentarz z dużym limitem" 0 /bin/bash "$V/skan/inwentarz-plikow.sh" --vault "$NV" --limit 1000
LISTA_P=$(grep -v '^#' "$MAN" | cut -f1 | grep "/Docs/Projects/" | sed "s|.*/Docs/Projects/||" | LC_ALL=C sort | tr '\n' ' ')
check "przeczytane tylko dozwolone typy ($LISTA_P)" test "$LISTA_P" = "a.pdf b.txt c.md d.csv e.docx f.rtf g.doc sub/kept.md "
SK="$SC/files.skipped.tsv"
for p in "token.txt	secret-content" "deep/er/notes.md	secret-content" "deep/headers.txt	secret-content" \
         "big.txt	too-large" "h.pptx	office-not-read" "i.xlsx	office-not-read" "j.png	other-type" \
         "key.pem	secret-name" "cert.p12	secret-name" "id_rsa	secret-name" "vault.kdbx	secret-name" \
         "passwords.csv	secret-name" "1Password Export.1pux	secret-name" "bitwarden_export.json	secret-name" \
         "login.keychain-db	secret-name" ".env	secret-name" ".hidden.txt	hidden" \
         "node_modules/	excluded-folder" ".git/	excluded-folder" "Library/	excluded-folder" \
         "sub/.secret/	excluded-folder" "link-out	link" "s-link.md	link"; do
    check "pominięte: $(printf '%s' "$p" | tr '\t' ' ')" grep -qF "Docs/Projects/$p" "$SK"
done
check "spis bez treści plików" test -z "$(grep -l 'ghp_\|content a.pdf' "$SC"/files.*.tsv)"
cat > "$R/zgody-off.ndjson" <<'EOF'
{"v":1,"ev":"consent","id":"d.files","group":"data","title":"Folders I choose","body":"…","unlocks":[],"on":false,"default":false,"available":true,"at":"","source":"","scope":["~/Docs/Projects"]}
EOF
rm -rf "$SC"
code_is "bez zgody -> 11" 11 env FAKE_ZGODY="$R/zgody-off.ndjson" /bin/bash "$V/skan/inwentarz-plikow.sh" --vault "$NV"
check "bez zgody: nic nie powstało" test ! -e "$SC"
sed 's|"scope":\["~/Docs/Projects","[^"]*"\]|"scope":["~/Library/Secret"]|' "$R/zgody-1.ndjson" > "$R/zgody-lib.ndjson"
code_is "folder w ~/Library -> 22" 22 env FAKE_ZGODY="$R/zgody-lib.ndjson" /bin/bash "$V/skan/inwentarz-plikow.sh" --vault "$NV"

echo "== E3-9 whatsapp_extract.py"
WA="$R/wa"; "$PY" -I "$TEST/fikstury/zrob_whatsapp.py" "$WA" "$MO_SETUP_NOW"
cat > "$R/zgody-wa-on.ndjson" <<'EOF'
{"v":1,"ev":"consent","id":"d.whatsapp","group":"data","title":"WhatsApp","body":"…","unlocks":["fda"],"on":true,"default":false,"available":true,"at":"2026-11-15T11:00:00Z","source":"app","scope":[]}
EOF
WX="$PY -I $V/skan/whatsapp_extract.py --db-path $WA/ChatStorage.sqlite --contacts-path $WA/ContactsV2.sqlite"
OUTW="$MO_SETUP_HOME/scan/whatsapp"
code_is "bez zgody (silnik: zgoda wyłączona) -> 11" 11 env FAKE_ZGODY="$R/zgody-1.ndjson" $WX --out "$OUTW" --chats "Work group"
check "bez zgody: nic nie powstało" test ! -e "$OUTW"
code_is "bez zgody, baza nie istnieje -> dalej 11 (zgoda przed bazą)" 11 env FAKE_ZGODY="$R/zgody-1.ndjson" "$PY" -I "$V/skan/whatsapp_extract.py" --db-path "$R/nie-ma.sqlite" --out "$OUTW" --chats x
code_is "bez wyboru rozmów -> 2" 2 $WX --zgody "$R/zgody-wa-on.ndjson" --out "$OUTW"
code_is "--list" 0 $WX --zgody "$R/zgody-wa-on.ndjson" --list
check "--list: nazwy rozmów" sh -c "grep -q '^Work group	' '$R/last.out' && grep -q '^Family	' '$R/last.out'"
check "--list: bez treści wiadomości" test -z "$(grep -E 'WORK-|FAMILY-|ALICE-' "$R/last.out")"
code_is "ekstrakt Work group, 30 dni (zgoda z silnika)" 0 env FAKE_ZGODY="$R/zgody-wa-on.ndjson" $WX --out "$OUTW" --chats "Work group"
WF="$OUTW/work-group.md"
check "tylko wskazana rozmowa" test "$(ls "$OUTW" | LC_ALL=C sort | tr '\n' ' ')" = "manifest.tsv work-group.md "
check "okno dni: 1, 10, 29 dni są" sh -c "grep -q WORK-RECENT '$WF' && grep -q WORK-TEN '$WF' && grep -q WORK-TWENTYNINE '$WF'"
check "okno dni: 31 i 60 dni nie ma" test -z "$(grep -E 'WORK-THIRTYONE|WORK-SIXTY' "$WF")"
check "inne rozmowy nie trafiły" test -z "$(grep -rE 'FAMILY-|ALICE-' "$OUTW")"
check "telefon zastąpiony [phone]" sh -c "grep -q 'call me at \[phone\] tomorrow' '$WF' && ! grep -q '600 111 222' '$WF'"
check "token zastąpiony [redacted]" sh -c "grep -q 'token \[redacted\] here' '$WF' && ! grep -q ghp_ '$WF'"
check "nadawca bez nazwy -> Contact 1" grep -q '· Contact 1: WORK-RECENT' "$WF"
check "nadawca z kontaktu grupy -> nazwa" grep -q '· Bobby: WORK-TEN' "$WF"
check "moje wiadomości -> Me" grep -q '· Me: WORK-TWENTYNINE' "$WF"
check "zdjęcie bez treści opisane" grep -q '\[image\]' "$WF"
check "pliki ekstraktu 0600, katalog 0700" sh -c "test \$(stat -f %Lp '$WF') = 600 && test \$(stat -f %Lp '$OUTW') = 700"
code_is "limit wiadomości 2" 0 $WX --zgody "$R/zgody-wa-on.ndjson" --out "$R/wa-lim" --chats "Work group" --max-messages 2
check "limit: zostają 2 najnowsze" sh -c "test \$(grep -c '^- ' '$R/wa-lim/work-group.md') = 2 && grep -q WORK-RECENT '$R/wa-lim/work-group.md' && ! grep -q WORK-TEN '$R/wa-lim/work-group.md'"
code_is "nieistniejąca rozmowa -> 22" 22 $WX --zgody "$R/zgody-wa-on.ndjson" --out "$R/wa-x" --chats "Nope"
check "oryginalna baza bez plików -wal/-journal po odczycie" test -z "$(ls "$WA" | grep -E 'journal|-wal|-shm')"

echo "== E3-10 plan.json, settings.json, CLAUDE.md"
"$PY" -I - "$V/budowniczy/plan.json" "$V/budowniczy" <<'PY' > "$R/plan.out" 2>&1
import json, os, sys
plan = json.load(open(sys.argv[1], encoding="utf-8"))
ids = [s["id"] for s in plan["stages"]]
assert ids == ["01-interview", "02-files", "03-mail", "04-whatsapp", "05-weave"], ids
known = {"d.files", "d.gmail", "d.calendar", "d.whatsapp"}
for s in plan["stages"]:
    p = s["prompt"]
    assert len(p) <= 300 and "\n" not in p and "\r" not in p and not p.startswith("-"), s["id"]
    assert all(ord(c) >= 32 for c in p), s["id"]
    assert 0 < len(s["agent"]) <= 48, s["id"]
    assert set(s["consents"]) <= known, s["id"]
    assert s["done"] == "_claude/budowniczy/stan/%s.done" % s["id"], s["id"]
    assert os.path.isfile(os.path.join(sys.argv[2], s["id"] + ".md")), s["id"]
    assert ("_claude/budowniczy/%s.md" % s["id"]) in p, s["id"]
print("ok")
PY
check "plan.json: prompty ≤ 300, jeden wiersz, nie od -, nazwy ≤ 48, pliki etapów istnieją" grep -qx ok "$R/plan.out"
check "plan.json: plutil" plutil -convert xml1 -o /dev/null "$V/budowniczy/plan.json"
SJ="$V/starter/.claude/settings.json"
check "settings.json: plutil" plutil -convert xml1 -o /dev/null "$SJ"
check "settings.json: brak trybu pomijania pozwoleń" test -z "$(grep -n '"bypassPermissions"\|"dontAsk"' "$SJ")"
check "settings.json: tryb acceptEdits + blokada pomijania" \
    "$PY" -I -c 'import json,sys; p=json.load(open(sys.argv[1]))["permissions"]; sys.exit(0 if p["defaultMode"]=="acceptEdits" and p["disableBypassPermissionsMode"]=="disable" else 1)' "$SJ"
for r in 'Bash(git push *)' 'Bash(git remote add *)' 'Bash(sudo *)' 'Bash(rm -rf *)' 'Bash(curl *)' 'Bash(wget *)' 'Read(~/.ssh/**)' 'Read(~/.claude/**)'; do
    check "settings.json: zakaz $r" grep -qF "\"$r\"" "$SJ"
done
for r in '_claude/9-automation/**' '.githooks/**' '.claude/**' '.git/**' '.obsidian/**' '_claude/zgody.md' '_claude/budowniczy/*.md' '_claude/budowniczy/plan.json'; do
    check "settings.json: zakaz edycji $r (od korzenia projektu i na każdej głębokości)" sh -c 'grep -qF "\"Edit(/$1)\"" "$2" && grep -qF "\"Edit(**/$1)\"" "$2"' _ "$r" "$SJ"
done
"$PY" -I - "$SJ" <<'PERM' > "$R/perm.out" 2>&1
import json, sys
p = json.load(open(sys.argv[1]))["permissions"]
# Skrypty uruchamiane przez hooki i polecenia z listy dozwolonych nie mogą być edytowalne bez pytania.
for h in ["_claude/9-automation/", ".githooks/", ".claude/", ".git/"]:
    assert "Edit(/%s**)" % h in p["deny"], h
# Dozwolone polecenia git nie przyjmują dowolnych opcji (git log/diff --output zapisuje dowolny plik):
# gwiazdka wolno tylko po " -- " (ścieżki) ; git status nie zapisuje plików.
for r in p["allow"]:
    if r.startswith("Bash(git "):
        body = r[len("Bash("):-1]
        assert "*" not in body or body.endswith(" -- *") or body == "git status *", r
assert "Bash(git *--out*)" in p["deny"]
print("ok")
PERM
check "settings.json: hookowane skrypty chronione, git bez dowolnych opcji" grep -qx ok "$R/perm.out"
check "settings.json: brak reguł Write(ścieżka), których Claude Code nie dopasowuje" test -z "$(grep -E '"(Write|Glob|NotebookEdit)\(' "$SJ")"
if [ -f "$V/../../docs/wp/WP-ENABLER.md" ]; then
    awk '/^### 5.4/{f=1} f&&/^```$/{c++; if(c==1){next} if(c==2){exit}} f&&c==1' "$V/../../docs/wp/WP-ENABLER.md" > "$R/zasady-spec.txt"
    check "fikstura reguł = §5.4 specyfikacji" cmp -s "$R/zasady-spec.txt" "$TEST/fikstury/zasady-5.4.txt"
fi
"$PY" -I -c 'import sys; r=open(sys.argv[1],encoding="utf-8").read().rstrip("\n"); sys.exit(0 if all(r in open(p,encoding="utf-8").read() for p in sys.argv[2:]) else 1)' \
    "$TEST/fikstury/zasady-5.4.txt" "$V/starter/CLAUDE.md" "$NV/CLAUDE.md" "$V/budowniczy/README.md"
[ $? = 0 ] && ok "CLAUDE.md startera, założonego vaulta i README budowniczego: dziesięć reguł dosłownie" || nok "reguły §5.4 nie są dosłowne"
# §8 startera (przewodniki modularOS) nie robi wyjątku od reguły 1: wskazanie, gdzie leży przewodnik, i praca na
# wklejonym tekście albo na źródle z `_claude/zgody.md`, bez czytania pliku spoza zgód „za pytaniem”.
S8=$(sed -n '/^## 8\. About modularOS on this Mac/,$p' "$V/starter/CLAUDE.md")
check "§8 startera: jest" test -n "$S8"
check "§8 startera: tylko wklejone albo źródło ON z zgody.md" grep -qF 'you work only with what the owner pastes into the conversation, or with a source that `_claude/zgody.md` lists as ON' <<<"$S8"
check_not() { local n=$1; shift; if "$@"; then nok "$n"; else ok "$n"; fi; }
check_not "§8 startera: bez czytania przewodnika za zgodą spoza zgody.md" grep -qiE 'ask the owner before you read|then read only these guides|answer from its guides' <<<"$S8"

echo "== etap 2 (tor REPO): --sprawdz, dowiązania, ukryte foldery, --na-sucho, granice ekstraktora"
# zarejestruj-vault.sh --sprawdz (K-5): tylko odczyt, także przy otwartym Obsidianie
rm -f "$OJ"
code_is "--sprawdz bez obsidian.json -> 3" 3 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --sprawdz
check "--sprawdz bez obsidian.json: pliku nie założył" test ! -e "$OJ"
cp "$TEST/fikstury/obsidian.json" "$OJ"; ORYG=$(shasum -a 256 < "$OJ")
code_is "--sprawdz: vault nieznany -> 3" 3 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --sprawdz
code_is "--sprawdz przy otwartym Obsidianie: dalej 3, nie 10" 3 env FAKE_OBSIDIAN_RUNNING=1 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --sprawdz
code_is "rejestracja przed --sprawdz" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV"
code_is "--sprawdz: vault znany -> 0" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --sprawdz
code_is "--sprawdz przez dowiązanie do vaulta -> 0" 0 sh -c "ln -sfn '$NV' '$R/link-do-vaulta' && /bin/bash '$V/zarejestruj-vault.sh' --vault '$R/link-do-vaulta' --sprawdz"
SUM1=$(shasum -a 256 < "$OJ")
code_is "--sprawdz drugi raz" 0 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --sprawdz
check "--sprawdz niczego nie zapisuje" test "$(shasum -a 256 < "$OJ")" = "$SUM1"
code_is "--sprawdz z --przywroc -> 2" 2 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --sprawdz --przywroc
printf '{"vaults":[]}' > "$OJ"
code_is "--sprawdz: zły kształt -> 22" 22 /bin/bash "$V/zarejestruj-vault.sh" --vault "$NV" --sprawdz
cp "$TEST/fikstury/obsidian.json" "$OJ"
# strażnik ścieżek rozwiązuje dowiązania: dowiązanie w /private/tmp prowadzące poza nie jest odrzucane
ln -sfn /usr/share "$R/link-poza"
code_is "zaloz-vault.sh: cel przez dowiązanie poza /private/tmp -> 2" 2 /bin/bash "$V/zaloz-vault.sh" --cel "$R/link-poza/mo-vault-test" --tryb nowy
check "dowiązanie: komunikat o dowiązaniu" grep -q 'through a link' "$R/last.err"
check "dowiązanie: nic nie powstało poza piaskownicą" test ! -e /usr/share/mo-vault-test
code_is "wtyczka.sh: vault przez dowiązanie poza /private/tmp -> 2" 2 /bin/bash "$V/wtyczka.sh" --vault "$R/link-poza" --zrodlo "$TEST/fikstury/wtyczka-v1"
mkdir -p "$R/w-piaskownicy"; ln -sfn "$R/w-piaskownicy" "$R/link-w"
code_is "dowiązanie w obrębie /private/tmp przechodzi (na sucho)" 0 /bin/bash "$V/zaloz-vault.sh" --cel "$R/link-w/V" --tryb nowy --na-sucho
# check_folder odrzuca ukryte foldery domowe (~/.aws, ~/.config…)
mkdir -p "$HOME/.aws/projekty" "$HOME/.config"
for ukr in '~/.aws/projekty' '~/.config'; do
    sed "s|\"scope\":\[\"~/Docs/Projects\",\"$HOME/Docs/Notes\"\]|\"scope\":[\"$ukr\"]|" "$R/zgody-1.ndjson" > "$R/zgody-ukryte.ndjson"
    code_is "ukryty folder domowy $ukr odrzucony -> 22" 22 env FAKE_ZGODY="$R/zgody-ukryte.ndjson" /bin/bash "$V/zgody-do-vaulta.sh" --vault "$NV"
    check "ukryty folder $ukr: powód w komunikacie" grep -q 'hidden folder' "$R/last.err"
done
# skan/inwentarz-plikow.sh --na-sucho
rm -rf "$SC"
code_is "inwentarz --na-sucho -> 0" 0 /bin/bash "$V/skan/inwentarz-plikow.sh" --vault "$NV" --na-sucho
check "inwentarz --na-sucho: nic nie powstało" test ! -e "$SC"
check "inwentarz --na-sucho: pokazuje foldery" sh -c "grep -q '~/Docs/Projects' '$R/last.out' && grep -q 'Dry run' '$R/last.out'"
code_is "inwentarz --na-sucho bez zgody -> 11" 11 env FAKE_ZGODY="$R/zgody-off.ndjson" /bin/bash "$V/skan/inwentarz-plikow.sh" --vault "$NV" --na-sucho
# whatsapp_extract.py: --na-sucho
rm -rf "$R/wa-sucho"
code_is "whatsapp --list --na-sucho -> 0" 0 $WX --zgody "$R/zgody-wa-on.ndjson" --list --na-sucho
check "whatsapp --list --na-sucho: bez nazw rozmów" test -z "$(grep -E 'Work group|Family' "$R/last.out")"
code_is "whatsapp --chats --na-sucho -> 0" 0 $WX --zgody "$R/zgody-wa-on.ndjson" --out "$R/wa-sucho" --chats "Work group" --na-sucho
check "whatsapp --na-sucho: nic nie powstało" test ! -e "$R/wa-sucho"
# --zgody działa tylko w testach
code_is "whatsapp --zgody poza piaskownicą -> 2" 2 env MO_SETUP_SANDBOX_ONLY= $WX --zgody "$R/zgody-wa-on.ndjson" --list
check "whatsapp --zgody poza piaskownicą: komunikat" grep -q 'only for tests' "$R/last.err"
# odmowa roota i bezpiecznik piaskownicy
code_is "whatsapp jako root -> 2" 2 env MO_SETUP_TEST_EUID=0 $WX --zgody "$R/zgody-wa-on.ndjson" --list
code_is "whatsapp bez MO_SETUP_ROOT -> 2" 2 env MO_SETUP_ROOT= $WX --zgody "$R/zgody-wa-on.ndjson" --list
code_is "whatsapp: baza poza /private/tmp -> 2" 2 "$PY" -I "$V/skan/whatsapp_extract.py" --db-path /usr/share/nie-ma.sqlite --contacts-path "$WA/ContactsV2.sqlite" --zgody "$R/zgody-wa-on.ndjson" --list
code_is "whatsapp: --out przez dowiązanie poza /private/tmp -> 2" 2 $WX --zgody "$R/zgody-wa-on.ndjson" --out "$R/link-poza/wa" --chats "Work group"
# --out wewnątrz vaulta odrzucone
code_is "whatsapp: --out w vaulcie (wykryty po _claude/) -> 2" 2 $WX --zgody "$R/zgody-wa-on.ndjson" --out "$NV/_transcripts-backlog/wa" --chats "Work group"
check "whatsapp: --out w vaulcie: nic nie powstało" test ! -e "$NV/_transcripts-backlog/wa"
mkdir -p "$R/inny-vault"
code_is "whatsapp: --out w podanym --vault -> 2" 2 $WX --zgody "$R/zgody-wa-on.ndjson" --out "$R/inny-vault/wa" --vault "$R/inny-vault" --chats "Work group"
# odmowa macOS przy folderze WhatsApp (bez prawa odczytu) -> 10, nie 12
mkdir -p "$R/wa-zamkniete"; chmod 000 "$R/wa-zamkniete"
code_is "whatsapp: folder bez prawa odczytu -> 10" 10 "$PY" -I "$V/skan/whatsapp_extract.py" --db-path "$R/wa-zamkniete/ChatStorage.sqlite" --contacts-path "$WA/ContactsV2.sqlite" --zgody "$R/zgody-wa-on.ndjson" --list
chmod 700 "$R/wa-zamkniete"
code_is "whatsapp: brak bazy -> 12" 12 "$PY" -I "$V/skan/whatsapp_extract.py" --db-path "$R/wa-zamkniete/ChatStorage.sqlite" --contacts-path "$WA/ContactsV2.sqlite" --zgody "$R/zgody-wa-on.ndjson" --list
# wzorzec telefonu nie łapie dat
"$PY" -I - "$V/skan" <<'PY' > "$R/telefon.out" 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import whatsapp_extract as w
cases = {
    "meet 2026-11-15 at 10:30": "meet 2026-11-15 at 10:30",
    "deadline 15.11.2026 10:30 sharp": "deadline 15.11.2026 10:30 sharp",
    "from 01/12/2026 to 2026.12.24": "from 01/12/2026 to 2026.12.24",
    "call +48 600 700 800 now": "call [phone] now",
    "call me at 600 111 222 tomorrow": "call me at [phone] tomorrow",
    "office (22) 123-45-67": "office ([phone]",
}
bad = [(k, w.clean(k)) for k, v in cases.items() if w.clean(k) != v]
print("ok" if not bad else bad)
PY
check "telefony zastąpione, daty zostają ($(head -c 200 "$R/telefon.out"))" grep -qx ok "$R/telefon.out"

echo "== atrapy i granice"
check "żaden skrypt nie wołał prawdziwego pgrep (tylko atrapa)" test "$(command -v pgrep)" = "$TEST/atrapy/pgrep"
check "zero zdalnych repo w założonych vaultach" test -z "$(git -C "$NV" remote; git -C "$HOME/Documents/V2" remote)"

export PATH=$ORIG_PATH
echo
echo "PASS: $PASS  FAIL: $FAIL  (katalog próby: $R)"
[ "$FAIL" = 0 ] && rm -rf "$R"
[ "$FAIL" = 0 ]
