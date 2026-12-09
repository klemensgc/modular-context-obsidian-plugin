#!/bin/bash
# Testy silnika enabler/bin/modularos-setup na atrapach (WP-ENABLER.md §9, kryteria E1-1…E1-12).
# Nic nie instaluje: wszystko dzieje się w /private/tmp/mo-enabler-e1/ z podmienionym HOME i sztucznym
# korzeniem. Uruchomienie: bash enabler/test/test-setup.sh  (kod 0 = wszystko zielone)

. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
mkdir -p "$T_BASE"

# ─────────────────────────────────────────────────────────
t_begin "E1-1 składnia, bash 3.2, bez jq/Pythona/Node"
check "bash -n silnika" /bin/bash -n "$ENGINE"
eq "/bin/bash to 3.2" "$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}')" "3.2"
deps=$(grep -nE '(^|[;&|(]|then|do|\$\() *(jq|python3?|node|npm|npx) ' "$ENGINE" | grep -v '^\s*#')
eq "silnik nie woła jq, python, node, npm" "$deps" ""
hasnt "bez declare -A, mapfile, \${x,,} (bash 4+)" "$(grep -nE 'declare -A|mapfile|readarray|\$\{[A-Za-z_]+,,\}|\$\{[A-Za-z_]+\^\^\}' "$ENGINE")" ":"
if command -v shellcheck >/dev/null 2>&1; then
  check "shellcheck -S error" shellcheck -S error -s bash "$ENGINE"
else
  echo "  (shellcheck nie jest zainstalowany: pominięty; niczego nie instaluję)"
fi

# ─────────────────────────────────────────────────────────
t_begin "E1-2 wzorcowe strumienie z Załącznika A bajt w bajt"
sb_new a1
jrun A1 3 check --json --phase bootstrap --only mac,clt,brew
check "A1 = zlote/A1 (cmp)" cmp -s "$OUT" "$ZLOTE/A1-check-czysty-mac.ndjson"
sb_new a2; sb_clt; sb_brew
jrun A2 0 fix brew-path --json --dry-run
check "A2 = zlote/A2 (cmp)" cmp -s "$OUT" "$ZLOTE/A2-fix-brew-path-na-sucho.ndjson"
sb_new a3; sb_claude; sb_consent t.claude
jrun A3 10 fix claude-login --json
check "A3 = zlote/A3 (cmp)" cmp -s "$OUT" "$ZLOTE/A3-fix-claude-login-bez-terminala.ndjson"
eq "A3: bez terminala nie uruchomiono claude auth login" "$(grep -c 'claude auth login' "$SB/calls.log")" "0"

# ─────────────────────────────────────────────────────────
t_begin "E1-3 każdy krok bootstrap: brak → fix → gotowe; drugi fix niczego nie zmienia"
XREPO=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
for id in clt brew brew-path packages claude claude-login gh-login repo app; do
  sb_new "e13-$id"; XENV=("${XREPO[@]}"); sb_until "$id"; sb_all_consents
  jrun "przed-$id" 3 check --json --only "$id"
  eq "$id: przed naprawą nie ok" "$( [ "$(step_state "$OUT" "$id")" != ok ] && echo tak)" "tak"
  jrun "fix-$id" 0 fix "$id" --json
  jrun "po-$id" 0 check --json --only "$id"
  eq "$id: po naprawie ok" "$(step_state "$OUT" "$id")" "ok"
  c1=$(changes)
  jrun "fix2-$id" 0 fix "$id" --json
  eq "$id: drugi fix bez wywołań zmieniających stan" "$(changes)" "$c1"
  eq "$id: drugi fix bez zdarzeń cmd" "$(grep -c '"ev":"cmd"' "$OUT")" "0"
done
# szczegóły wybranych kroków
sb_new e13-clt-detal; XENV=(MO_SETUP_ASSUME_TTY=1); sb_all_consents
jrun clt-detal 0 fix clt --json
has "clt: etykieta najnowszych CLT z softwareupdate -l" "$(cat "$OUT")" 'sudo softwareupdate -i \"Command Line Tools for Xcode-16.4\"'
has "clt: znacznik installondemand usunięty na końcu" "$(calls)" "CHANGE sudo rm -f /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
sb_new e13-brew-detal; XENV=(MO_SETUP_ASSUME_TTY=1); sb_clt; sb_all_consents
jrun brew-detal 0 fix brew --json
has "brew: instalator najpierw do pliku" "$(calls)" "CHANGE curl -o $SB/home/.modular-context/setup/tmp/brew-install.sh https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"
has "brew: analytics off zaraz po instalacji" "$(calls)" "CHANGE brew analytics off"
has "brew: sudo -v przed instalatorem" "$(calls)" "READ sudo -v"
sb_new e13-pkg-czesc; XENV=(MO_SETUP_ASSUME_TTY=1); sb_until packages; sb_tool python3 git jq; sb_all_consents
jrun pkg-czesc 0 fix packages --json
has "packages: brew install tylko brakujących" "$(calls)" "CHANGE brew install node ripgrep gh uv wget"
sb_new e13-claude-path; XENV=(MO_SETUP_ASSUME_TTY=1); sb_all_consents
jrun claude-path 0 fix claude --json
has "claude: wiersz ~/.local/bin w ~/.zprofile ze znacznikiem" "$(cat "$SB/home/.zprofile")" '# modularOS setup
export PATH="$HOME/.local/bin:$PATH"'
sb_new e13-claude-stary; XENV=(MO_SETUP_ASSUME_TTY=1); sb_claude; st claude_version 2.1.200; sb_all_consents
jrun claude-stary-check 3 check --json --only claude
eq "claude 2.1.200: outdated" "$(step_state "$OUT" claude)" "outdated"
jrun claude-stary 0 fix claude --json
has "claude za stary: claude update" "$(calls)" "CHANGE claude update"
sb_new e13-node-stary; XENV=(MO_SETUP_ASSUME_TTY=1); sb_until packages; sb_pkgs; st node_version 20.11.0; sb_all_consents
jrun node-stary-check 3 check --json --only packages
eq "node 20: packages outdated" "$(step_state "$OUT" packages)" "outdated"
has "node 20: items mówią outdated" "$(cat "$OUT")" '{"name":"node","state":"outdated","version":"20.11.0"}'

# ─────────────────────────────────────────────────────────
t_begin "E1-4 bez CLT silnik nie uruchamia git ani python3"
sb_new e14; sb_all_consents
jrun e14-check 3 check --json --phase all
jrun e14-plan 0 plan --json --phase all
eq "dziennik wywołań bez git i python3" "$(grep -E '^(READ|CHANGE) (git|python3)( |$)' "$SB/calls.log")" ""
P=$(grep '"id":"packages"' "$SB/e14-check.ndjson")
has "packages: python3 bez CLT liczony jako brakujący" "$P" '{"name":"python3","state":"missing"}'
has "packages: git bez CLT liczony jako brakujący" "$P" '{"name":"git","state":"missing"}'

# ─────────────────────────────────────────────────────────
t_begin "E1-5 kody 11, 12, 2 (root), 14 (Intel, stary macOS), 13 (bez admina)"
sb_new e15-zgoda; sb_clt; sb_brew
jrun bez-zgody 11 fix brew-path --json
has "bez zgody: reason consent" "$(cat "$OUT")" '"reason":"consent"'
sb_new e15-zal; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun zaleznosc 12 fix brew --json
has "zależność: reason deps" "$(cat "$OUT")" '"reason":"deps"'
sb_new e15-root; XENV=(MO_SETUP_TEST_EUID=0)
jrun root 2 check --json
eq "root: zero wywołań atrap" "$(wc -l < "$SB/calls.log" | tr -d ' ')" "0"
sb_new e15-intel; st arch x86_64; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun intel 14 fix clt --json
jrun intel-check 3 check --json --only mac
has "Intel: zdanie po angielsku" "$(cat "$OUT")" "This Mac has an Intel processor."
sb_new e15-stary; st macos 13.6; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun stary-macos 14 fix claude --json
sb_new e15-admin; st noadmin; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun bez-admina 13 fix clt --json
jrun bez-admina-check 3 check --json --only mac
has "bez admina: zdanie" "$(cat "$OUT")" "This account is not an administrator."
sb_new e15-14; st macos 14.6
jrun macos14 0 check --json --only mac
has "macOS 14: działa, z uwagą o Homebrew" "$(cat "$OUT")" "Homebrew prefers macOS 15."
sb_new e15-dysk; st free_gb 8
jrun malo-miejsca 3 check --json --only mac
has "mało miejsca: zdanie z liczbą GB" "$(cat "$OUT")" "Only 8 GB free on this Mac."
sb_new e15-arg
jrun zly-krok 2 fix nie-ma-takiego --json
jrun zla-opcja 2 check --json --bzdura
jrun zla-faza 2 check --json --phase kosmos
jrun app-fixer 2 fix daemon --json

# ─────────────────────────────────────────────────────────
t_begin "E1-6 --dry-run i plan: zero zmian stanu, zero zapisów poza katalogiem stanu"
sb_new e16; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
before=$(tree_snapshot); c0=$(changes)
jrun plan-all 0 plan --json --phase all
for id in clt brew brew-path packages claude claude-login gh-login repo app obsidian vault plugin claude-perms; do
  jrun "dry-$id" 0 fix "$id" --json --dry-run
done
eng run --dry-run > "$SB/run-dry.txt" 2>&1; rc=$?
eq "run --dry-run: kod 0" "$rc" "0"
has "run --dry-run: mówi, że nic nie zmienił" "$(cat "$SB/run-dry.txt")" "Dry run: nothing was changed."
jrun undo-dry 0 undo brew --json --dry-run
eq "zero wywołań zmieniających stan" "$(changes)" "$c0"
eq "drzewo root/ i home/ bez zmian (poza stanem silnika)" "$(tree_snapshot)" "$before"
has "plan: polecenia z dry:true" "$(cat "$SB/plan-all.ndjson")" '"sh":"sudo touch /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress","sudo":true,"why":"Ask macOS to offer the Apple developer tools for download.","dry":true'
eq "plan: żadnego cmd z dry:false" "$(grep -c '"dry":false}' "$SB/plan-all.ndjson")" "0"

# ─────────────────────────────────────────────────────────
t_begin "E1-7 wrogie napisy w wyjściu poleceń dalej dają poprawny JSON"
sb_new e17; sb_clt; sb_all_consents; st hostile_out; st long_out; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun wrogie 0 fix brew --json
has "cudzysłów, ukośnik, tabulator, ESC i polskie znaki zakodowane" "$(cat "$OUT")" '"line":"quote \" backslash \\ tab \t esc \u001b[1m zażółć"'
has "wiersz ponad 8 KiB przycięty z cut:true" "$(cat "$OUT")" '"cut":true'
maxlen=$(LC_ALL=C awk '{ if (length($0) > m) m = length($0) } END { print m }' "$OUT")
check "żaden wiersz nie przekracza 8 KiB ($maxlen B)" [ "$maxlen" -le 8192 ]
sb_new e17b; mkdir -p "$SB/home/\"dziwny\" \\folder zażółć"
jrun wroga-sciezka 0 consent set d.files on --path "$SB/home/\"dziwny\" \\folder zażółć" --json
has "zgoda: wroga ścieżka w scope zakodowana" "$(cat "$OUT")" '\"dziwny\" \\folder zażółć"]'
mkdir -p "$SB/home/Tab	folder"
jrun sciezka-z-tabulatorem 2 consent set d.files on --path "$SB/home/Tab	folder" --json

# ─────────────────────────────────────────────────────────
t_begin "E1-8 rejestr: tylko to, co silnik zainstalował; undo rusza tylko rejestr"
sb_new e18; sb_until packages; sb_tool python3 jq; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun fix-pkg 0 fix packages --json
has "done: ledger true" "$(grep '"ev":"done"' "$OUT")" '"ledger":true'
jrun ledger 0 ledger --json
L=$(cat "$OUT")
has "rejestr: node z poleceniem cofnięcia" "$L" '"id":"packages","what":"Homebrew package: node","undo":"brew uninstall node"'
hasnt "rejestr: python zastany bez wpisu" "$L" "Homebrew package: python\""
hasnt "rejestr: Homebrew zastany bez wpisu" "$L" '"id":"brew"'
c0=$(nlines); c1=$(changes)
jrun undo-brew 0 undo brew --json
eq "undo brew (zastany): zero wywołań" "$(changes)" "$c1"
jrun undo-pkg 0 undo packages --json
U=$(sed -n "$((c0+1)),\$p" "$SB/calls.log")
has "undo packages: brew uninstall node" "$U" "CHANGE brew uninstall node"
hasnt "undo packages: nie rusza pythona" "$U" "uninstall python"
hasnt "undo packages: nie rusza jq" "$U" "uninstall jq"
jrun ledger-po 0 ledger --json
eq "po undo rejestr bez packages" "$(grep -c '"id":"packages"' "$OUT")" "0"
sb_new e18b; sb_until brew-path; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
echo "export FOO=1" > "$SB/home/.zprofile"
jrun bp 0 fix brew-path --json
jrun bp-undo 0 undo brew-path --json
eq "undo brew-path: zostaje tylko cudzy wiersz" "$(cat "$SB/home/.zprofile")" "export FOO=1"
check "undo brew-path: kopia ~/.zprofile w ~/modularOS-kopie" ls "$SB/home/modularOS-kopie/"zprofile-*

# ─────────────────────────────────────────────────────────
t_begin "E1-9 redakcja sekretów w out i w logu"
sb_new e19; sb_clt; sb_all_consents; st token_out; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun tokeny 0 fix brew --json
hasnt "out bez tokenu ghp_" "$(cat "$OUT")" "ghp_ABCDEFGHIJ"
has "out z [redacted]" "$(cat "$OUT")" '"line":"token [redacted] here"'
has "Bearer zredagowany, słowo zostaje" "$(cat "$OUT")" 'Authorization: Bearer [redacted]'
LOGT=$(cat "$SB/home/.modular-context/setup/log/"*-brew.log)
hasnt "log bez tokenu" "$LOGT" "ghp_ABCDEFGHIJ"
has "log z [redacted]" "$LOGT" "token [redacted] here"
eq "log ma prawa 0600" "$(stat -f '%Lp' "$SB/home/.modular-context/setup/log/"*-brew.log)" "600"
eq "katalog stanu ma prawa 0700" "$(stat -f '%Lp' "$SB/home/.modular-context/setup")" "700"

# ─────────────────────────────────────────────────────────
t_begin "E1-11 bezpiecznik piaskownicy"
sb_new e111
out=$(env -i HOME="$SB/home" PATH=/usr/bin:/bin MO_SETUP_SANDBOX_ONLY=1 /bin/bash "$ENGINE" check --json 2>&1); rc=$?
eq "bez MO_SETUP_ROOT: kod 2" "$rc" "2"
has "bez MO_SETUP_ROOT: zdanie" "$out" "Nothing was run."
out=$(env -i HOME=/Users/nikt PATH=/usr/bin:/bin MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_ROOT="$SB/root" /bin/bash "$ENGINE" check 2>&1); rc=$?
eq "HOME poza piaskownicą: kod 2" "$rc" "2"
eq "bezpiecznik: zero wywołań atrap" "$(wc -l < "$SB/calls.log" | tr -d ' ')" "0"

# ─────────────────────────────────────────────────────────
t_begin "E1-12 faza app: kształt wierszy, obsidian, vault, wtyczka, pozwolenia, konektory"
sb_new e112; sb_until app; sb_app; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun app-check 3 check --json --phase app
eq "faza app: 10 wierszy step" "$(grep -c '"ev":"step"' "$OUT")" "10"
eq "każdy wiersz ma komplet pól w kolejności" "$(grep '"ev":"step"' "$OUT" | grep -vc '^{"v":1,"ev":"step","id":"[a-z-]*","phase":"app","order":[0-9]*,"title":"[^"]*","state":"[a-z]*","level":"[a-z]*","detail":".*","fixer":"[a-z]*","run":"direct","needs":\[.*\],"consent":\[.*\],"deps":\[.*\],"minutes":\[[0-9]*,[0-9]*\],"undo":".*","items":\[.*\]}$')" "0"
eq "fda bez zgody WhatsApp: off" "$(step_state "$OUT" fda)" "off"
eq "gmail bez zgody: off" "$(step_state "$OUT" gmail)" "off"
eq "hooki bez demona: blocked" "$(step_state "$OUT" hooks)" "blocked"
jrun fix-obsidian 0 fix obsidian --json
has "obsidian: brew install --cask" "$(calls)" "CHANGE brew install --cask obsidian"
jrun vault-bez-sciezki 2 fix vault --json
eng config set vault.path "~/Vaults/Moj Vault" 2>/dev/null
eq "config get vault.path (~ rozwinięte)" "$(eng config get vault.path)" "$SB/home/Vaults/Moj Vault"
st obsidian_running
jrun vault-obsidian-otwarty 10 fix vault --json
has "Obsidian otwarty: prośba o zamknięcie" "$(cat "$OUT")" '"for":"click","hint":"Quit Obsidian, then press Fix again."'
unst obsidian_running
jrun fix-vault 0 fix vault --json
has "vault: zarejestruj-vault.sh wywołany" "$(calls)" "CHANGE zarejestruj-vault.sh --vault $SB/home/Vaults/Moj Vault"
has "vault: zaloz-vault.sh w trybie nowy" "$(calls)" "CHANGE zaloz-vault.sh --cel $SB/home/Vaults/Moj Vault --tryb nowy"
has "vault: polecenie z tyldą i cytowaniem" "$(cat "$SB/vault-obsidian-otwarty.ndjson")" "--cel ~/'Vaults/Moj Vault' --tryb nowy"
mkdir -p "$SB/wtyczka"; for f in main.js styles.css manifest.json mcp-server.js; do echo "// $f" > "$SB/wtyczka/$f"; done
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos MO_SETUP_PLUGIN_SRC="$SB/wtyczka")
jrun fix-plugin 0 fix plugin --json
check "wtyczka: cztery pliki w vaulcie" [ -f "$SB/home/Vaults/Moj Vault/.obsidian/plugins/modular-context/mcp-server.js" ]
jrun fix-perms 0 fix claude-perms --json
check "pozwolenia: plik w vaulcie, nie w ~/.claude" [ -f "$SB/home/Vaults/Moj Vault/.claude/settings.json" ] && [ ! -e "$SB/home/.claude" ]
jrun perms-ok 0 check --json --only claude-perms
eq "pozwolenia: ok" "$(step_state "$OUT" claude-perms)" "ok"
mkdir -p "$SB/home/.claude"; printf '{"permissions":{"defaultMode":"bypassPermissions"}}\n' > "$SB/home/.claude/settings.json"
sumg=$(md5 -q "$SB/home/.claude/settings.json")
jrun perms-bypass 3 check --json --only claude-perms
eq "tryb pomijania globalnie: broken" "$(step_state "$OUT" claude-perms)" "broken"
jrun perms-bypass-fix 10 fix claude-perms --json
eq "plik globalny nietknięty" "$(md5 -q "$SB/home/.claude/settings.json")" "$sumg"
hasnt "silnik nigdzie nie zapisuje bypassPermissions" "$(grep -rl bypassPermissions "$SB/home/Vaults" 2>/dev/null)" "settings"
jrun ledger-app 0 ledger --json
has "rejestr: obsidian" "$(cat "$OUT")" '"id":"obsidian","what":"Obsidian","undo":"brew uninstall --cask obsidian"'
has "rejestr: vault (wyrejestrowanie, notatki zostają)" "$(cat "$OUT")" "zarejestruj-vault.sh --vault ~/'Vaults/Moj Vault' --przywroc"
# konektory
sb_consent d.gmail d.calendar
st daemon_up
printf 'claude.ai Gmail: https://gmail.mcp.claude.com/mcp - ✓ Connected\nclaude.ai Google Calendar: https://gcal.mcp.claude.com/mcp - ! Needs authentication\n' > "$SB/stan/mcp_list"
st claude_logged
jrun konektory 3 check --json --only gmail,calendar
eq "Gmail połączony: ok" "$(step_state "$OUT" gmail)" "ok"
eq "Kalendarz wymaga logowania: missing" "$(step_state "$OUT" calendar)" "missing"
jrun fix-kalendarz 10 fix calendar --json
has "kalendarz: człowiek łączy w Claude" "$(cat "$OUT")" '"for":"browser"'
st hooks_result ok
jrun hooki 0 check --json --only hooks
eq "hooki ok z dockd hooks status" "$(step_state "$OUT" hooks)" "ok"
st daemon_up
jrun demon 0 check --json --only daemon
eq "demon odpowiada: ok" "$(step_state "$OUT" daemon)" "ok"

# ─────────────────────────────────────────────────────────
t_begin "Przerwanie i wznowienie (pakiety)"
sb_new wzn; sb_until packages; sb_all_consents; st brew_fail_once; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun przerwane 20 fix packages --json
has "przerwane: done niesie kod polecenia" "$(grep '"ev":"done"' "$OUT")" '"code":1'
jrun ledger-czesc 0 ledger --json
eq "po przerwaniu rejestr ma to, co zdążyło się zainstalować" "$(grep -c '"id":"packages"' "$OUT")" "1"
jrun wznowione 0 fix packages --json
# D-8: git z narzędzi Apple wystarcza, Python 3.9 z narzędzi Apple nie (od 3.10), więc python dochodzi z Homebrew
has "pierwszy przebieg: git z CLT liczy się jako jest, python 3.9 nie" "$(calls)" "CHANGE brew install python node ripgrep gh jq uv wget"
eq "wznowienie instaluje tylko resztę" "$(grep -cx 'CHANGE brew install node ripgrep gh jq uv wget' "$SB/calls.log")" "1"
jrun ledger-calosc 0 ledger --json
eq "po wznowieniu rejestr ma wszystkie 7 doinstalowanych" "$(grep -c '"id":"packages"' "$OUT")" "7"

# ─────────────────────────────────────────────────────────
t_begin "Kroki czekające na człowieka"
sb_new czeka-clt; sb_all_consents; st clt_label_none; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun clt-okno 10 fix clt --json
has "brak etykiety: okno Apple" "$(calls)" "CHANGE xcode-select --install"
has "czeka na kliknięcie Install" "$(cat "$OUT")" '"for":"click","hint":"Click Install in the window from Apple. It takes 5 to 15 minutes."'
has "done: waiting" "$(grep '"ev":"done"' "$OUT")" '"state":"waiting"'
sb_new czeka-login; sb_claude; sb_consent t.claude; st claude_login_noop; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun login-czeka 10 fix claude-login --json
has "logowanie niedokończone: wait browser" "$(cat "$OUT")" '"for":"browser"'
sb_new czeka-repo; sb_until repo; sb_all_consents; st repo_noaccess; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun repo-zaproszenie-check 3 check --json --only repo
eq "brak dostępu do repo: waiting" "$(step_state "$OUT" repo)" "waiting"
jrun repo-zaproszenie 10 fix repo --json
has "repo: czeka na zaproszenie" "$(cat "$OUT")" '"for":"invite"'
sb_new repo-bez; sb_until repo; sb_all_consents
jrun repo-nieznane 0 check --json --only repo
eq "bez MO_REPO: unknown" "$(step_state "$OUT" repo)" "unknown"
jrun repo-nieznane-fix 2 fix repo --json
sb_new repo-obcy; sb_until repo; sb_all_consents; mkdir -p "$SB/home/modularos"; echo x > "$SB/home/modularos/notatka.txt"; XENV=(MO_REPO=demo/modularos)
jrun repo-obcy 22 fix repo --json
eq "obcy katalog: nietknięty" "$(cat "$SB/home/modularos/notatka.txt")" "x"

# ─────────────────────────────────────────────────────────
t_begin "Instalator startowy w trybie rozmowy (run --phase bootstrap) na czystym Macu"
sb_new run; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
printf '\n' | eng run --phase bootstrap > "$SB/run.txt" 2>&1; rc=$?
eq "run: kod 0" "$rc" "0"
R1=$(cat "$SB/run.txt")
has "run: zdanie o haśle" "$R1" "macOS asks for your Mac password. Nothing shows while you type, that is normal."
has "run: Enter albo Ctrl-C" "$R1" "Press Enter to start, or Ctrl-C to stop."
has "run: polecenie pokazane przed uruchomieniem" "$R1" '  $ HOMEBREW_NO_ANALYTICS=1 brew install python node git ripgrep gh jq uv wget'
has "run: jedno zakończenie" "$R1" "modularOS is open. Look at the top of your screen."
has "run: co dalej (Connect)" "$R1" "Next: modularOS shows “Connect your agents”. One click, and your agents appear at the notch."
has "run: Set Up po Connect" "$R1" "After that, Set Up offers Glauka, your advisors and more. Every step can be skipped."
has "run: droga do Set Up" "$R1" "You can add them later in modularOS: menu bar › Set Up…"
hasnt "run: bez starej nazwy kreatora" "$R1" "Set Up This Mac"
has "run: co zainstalowano" "$R1" "Installed or updated: Apple developer tools, Homebrew"
eq "run: jedno zakończenie (raz)" "$(grep -c 'Look at the top of your screen' "$SB/run.txt")" "1"
hasnt "run: bez zdań o przycisku Fix" "$R1" "press Fix"
hasnt "run: bez starego zakończenia" "$R1" "modularOS will now ask what it may do"
has "Obsidian poza pierwszym przebiegiem, z drogą" "$R1" "Not part of this setup: Obsidian and a vault. You can add them later in modularOS: menu bar › Set Up…"
hasnt "żaden krok Obsidiana w planie" "$R1" "brew install --cask obsidian"
has "run: otwiera aplikację" "$(calls)" "CHANGE open $SB/root/Applications/moduleONE.app"
hasnt "run: open bez zmiennych agenta" "$(calls)" "open-env-agent"
jrun run-po 0 check --json --phase bootstrap
eq "po run: wszystkie 10 kroków bootstrap ok" "$(grep -c '"state":"ok"' "$OUT")" "10"
jrun run-zgody 0 consent list --json
has "zgody z instalatora: source bootstrap" "$(grep '"id":"t.tools"' "$OUT")" '"on":true,"default":true,"available":true,"at":"2026-11-15T12:00:00Z","source":"bootstrap"'
has "t.obsidian nie zaznaczana w Terminalu" "$(grep '"id":"t.obsidian"' "$OUT")" '"source":""'
has "list: brak zapisu = off, domyślnie wyłączona" "$(grep '"id":"t.obsidian"' "$OUT")" '"on":false,"default":false'
jrun run-ledger 0 ledger --json
for id in clt brew brew-path packages claude claude-login gh-login repo app; do
  has "rejestr po run: $id" "$(cat "$OUT")" "\"id\":\"$id\""
done
c0=$(nlines)
printf '\n' | eng run --phase bootstrap > "$SB/run2.txt" 2>&1; rc=$?
eq "drugi run: kod 0" "$rc" "0"
# K-6 (etap 2): ponowne uruchomienie linii zawsze aktualizuje kod (git pull --ff-only); poza tym tylko open
eq "drugi run: zmienia tylko git pull i open" "$(sed -n "$((c0+1)),\$p" "$SB/calls.log" | grep '^CHANGE' | grep -v '^CHANGE open ' | grep -vc '^CHANGE git -C .* pull --ff-only$')" "0"
has "drugi run: aktualizacja kodu" "$(sed -n "$((c0+1)),\$p" "$SB/calls.log")" "CHANGE git -C $SB/home/modularos pull --ff-only"

# instalator uruchomiony z terminala agenta — aplikacja dostaje czyste środowisko (inaczej peer guard
# demona brał ją za agenta i widget dostawał 403 agent-caller).
t_begin "run z terminala agenta: aplikacja otwierana bez zmiennych agenta"
sb_new run-z-agenta; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli MC_TERMINAL_ID=obsidian:x:0:1)
printf '\n' | eng run --phase bootstrap > "$SB/run.txt" 2>&1; rc=$?
eq "run z agenta: kod 0" "$rc" "0"
has "run z agenta: otwiera aplikację" "$(calls)" "CHANGE open $SB/root/Applications/moduleONE.app"
hasnt "run z agenta: open bez CLAUDECODE, CLAUDE_CODE_*, MC_TERMINAL_ID" "$(calls)" "open-env-agent"
# Kontrola atrapy: wywołana wprost z tymi zmiennymi zgłasza je (test nie przechodzi „na pusto”).
env -i HOME="$SB/home" MO_SETUP_ROOT="$SB/root" MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR" \
  CLAUDECODE=1 /bin/bash "$SB/root/usr/bin/open" /x >/dev/null 2>&1
has "atrapa open widzi zmienne agenta, gdy są" "$(calls)" "READ open open-env-agent CLAUDECODE"
XENV=()

t_begin "run: przerwanie na logowaniu i wznowienie tą samą linią"
sb_new run-wzn; st claude_login_noop; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
printf '\n' | eng run > "$SB/r1.txt" 2>&1; rc=$?
eq "run staje na logowaniu: kod 10" "$rc" "10"
has "run: mówi, jak wznowić" "$(cat "$SB/r1.txt")" "Run the same line again to continue"
has "run: w Terminalu Enter zamiast przycisku Fix" "$(cat "$SB/r1.txt")" "Finish signing in to Claude in your browser, then press Enter here."
hasnt "run: bez „press Fix again” w Terminalu" "$(cat "$SB/r1.txt")" "press Fix again"
unst claude_login_noop
c0=$(nlines)
printf '\n' | eng run > "$SB/r2.txt" 2>&1; rc=$?
eq "wznowienie: kod 0" "$rc" "0"
hasnt "wznowienie: CLT nie instalowane drugi raz" "$(sed -n "$((c0+1)),\$p" "$SB/calls.log")" "softwareupdate -i"

t_begin "run: silnik z pobranego repo przejmuje przebieg (exec)"
sb_new run-exec; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
cp -R "$ATR" "$SB/atrapy"; mkdir -p "$SB/atrapy/repo-szablon/enabler/bin"; cp "$ENGINE" "$SB/atrapy/repo-szablon/enabler/bin/modularos-setup"
STUBDIR="$SB/atrapy"
printf '\n' | eng run > "$SB/r.txt" 2>&1; rc=$?
eq "exec: kod 0" "$rc" "0"
has "exec: przejście na silnik z repo" "$(cat "$SB/r.txt")" "Continuing with the setup tool from the downloaded code"
eq "exec: nagłówek raz" "$(grep -c '^modularOS setup ' "$SB/r.txt")" "1"
eq "exec: lista „Checking this Mac…” raz" "$(grep -c 'Checking this Mac' "$SB/r.txt")" "1"
eq "exec: plan raz" "$(grep -c 'This is what will run:' "$SB/r.txt")" "1"
# Kod prywatny (atrapa curl: info/refs = 401): plan wie, że logowanie będzie potrzebne, więc nie obiecuje pominięcia,
# a krok naprawdę się wykonuje. Kod publiczny (200): logowania do GitHuba nie ma w planie ani w przebiegu.
hasnt "exec: kod prywatny, plan nie obiecuje pominięcia logowania" "$(cat "$SB/r.txt")" "(skipped when the code can be downloaded without signing in)"
has "exec: kod prywatny, logowanie do GitHuba w planie" "$(sed -n '/This is what will run:/,$p' "$SB/r.txt")" "gh auth login"
has "exec: kod prywatny, logowanie do GitHuba wykonane" "$(calls)" "gh auth login"
has "exec: plan mówi, że Git może przyjść z narzędziami Apple" "$(cat "$SB/r.txt")" "(Git is skipped if Apple's developer tools bring it)"

t_begin "run bez terminala (z rury) i jako root"
sb_new run-rura
out=$(echo | env -i HOME="$SB/home" PATH=/usr/bin:/bin LANG=en_US.UTF-8 MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$ATR" /bin/bash "$ENGINE" run 2>&1); rc=$?
eq "run z rury: kod 2" "$rc" "2"
has "run z rury: poprawna linia" "$out" "bash ~/Downloads/start.sh"
eq "run z rury: zero wywołań atrap" "$(wc -l < "$SB/calls.log" | tr -d ' ')" "0"
sb_new run-zly; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun run-json 2 run --json

# ─────────────────────────────────────────────────────────
t_begin "Zgody: katalog, lista, set z walidacją folderów"
sb_new zgody
jrun katalog 0 consent catalog --json
eq "katalog: 13 zgód" "$(grep -c '"ev":"consent"' "$OUT")" "13"
has "t.tools: tekst z §3.1" "$(cat "$OUT")" "Everything is listed under “What was installed”, each with a way to remove it."
has "d.gmail domyślnie wyłączone" "$(grep '"id":"d.gmail"' "$OUT")" '"on":false,"default":false,"available":true'
has "iMessage niedostępny" "$(grep '"id":"d.imessage"' "$OUT")" '"available":false'
jrun niedostepna 2 consent set d.imessage on --json
mkdir -p "$SB/home/Dokumenty/Projekty" "$SB/home/Library/Mail" "$SB/home/.ssh" "$SB/inne"
jrun pliki-ok 0 consent set d.files on --path "$SB/home/Dokumenty/Projekty" --json
has "folder w scope (pełna ścieżka)" "$(cat "$OUT")" "\"scope\":[\"$(cd "$SB/home/Dokumenty/Projekty" && pwd -P)\"]"
jrun pliki-dom 2 consent set d.files on --path "$SB/home" --json
jrun pliki-library 2 consent set d.files on --path "$SB/home/Library/Mail" --json
jrun pliki-ssh 2 consent set d.files on --path "$SB/home/.ssh" --json
jrun pliki-poza 2 consent set d.files on --path "$SB/inne" --json
jrun pliki-brak 2 consent set d.files on --path "$SB/home/nie-ma" --json
eng config set vault.path "$SB/home/Dokumenty/Projekty/Vault" >/dev/null 2>&1; mkdir -p "$SB/home/Dokumenty/Projekty/Vault/notatki"
jrun pliki-w-vaulcie 2 consent set d.files on --path "$SB/home/Dokumenty/Projekty/Vault/notatki" --json
jrun pliki-nad-vaultem 2 consent set d.files on --path "$SB/home/Dokumenty" --json
args=(); for i in 1 2 3 4 5 6 7 8 9 10 11; do mkdir -p "$SB/home/f$i"; args+=(--path "$SB/home/f$i"); done
jrun pliki-11 2 consent set d.files on "${args[@]}" --json
jrun path-zla-zgoda 2 consent set d.gmail on --path "$SB/home/f1" --json
mkdir -p "$SB/home/.modular-context/setup/scan/whatsapp"; echo x > "$SB/home/.modular-context/setup/scan/whatsapp/a.md"
sb_consent d.whatsapp
jrun wa-off 0 consent set d.whatsapp off --json
check "cofnięcie zgody kasuje robocze ekstrakty" [ ! -e "$SB/home/.modular-context/setup/scan/whatsapp" ]
jrun lista 0 consent list --json
has "lista: whatsapp off" "$(grep '"id":"d.whatsapp"' "$OUT")" '"on":false'
jrun pliki-off 0 consent set d.files off --json
has "off czyści zakres" "$(grep '"id":"d.files"' "$OUT")" '"scope":[]'
jrun zla-wartosc 2 consent set t.tools maybe --json
eng config set repo "nie poprawne" >/dev/null 2>&1; eq "config: zły repo → 2" "$?" "2"
eng config set repo "demo/modularos" >/dev/null 2>&1; eq "config: repo ok" "$(eng config get repo)" "demo/modularos"

# ─────────────────────────────────────────────────────────
t_begin "Cofnięta zgoda zostaje cofnięta po ponownym uruchomieniu (linia instalacji jeszcze raz)"
# Jeden krok (brew-path) czeka, więc ponowny run przechodzi przez zapis zgód instalatora.
sb_new zgoda-trwala; sb_until brew-path; sb_pkgs; sb_claude; st claude_logged; st gh_logged; sb_repo; sb_app
sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
sb_consent d.gmail d.calendar
mkdir -p "$SB/home/.modular-context/setup/scan/gmail"; echo x > "$SB/home/.modular-context/setup/scan/gmail/a.md"
jrun trwala-gmail-off 0 consent set d.gmail off --json
jrun trwala-claude-off 0 consent set t.claude off --json
printf '\n' | eng run --phase bootstrap > "$SB/trwala-run.txt" 2>&1; rc=$?
eq "ponowny run: kod 0" "$rc" "0"
has "ponowny run naprawdę coś zrobił (brew-path)" "$(cat "$SB/home/.zprofile" 2>/dev/null)" "brew shellenv"
jrun trwala-lista 0 consent list --json
has "po ponownym run: Gmail nadal wyłączony, zapis z aplikacji" "$(grep '"id":"d.gmail"' "$OUT")" '"on":false,"default":false,"available":true,"at":"2026-11-15T12:00:00Z","source":"app"'
has "po ponownym run: t.claude nadal wyłączona" "$(grep '"id":"t.claude"' "$OUT")" '"on":false'
has "po ponownym run: Kalendarz nietknięty" "$(grep '"id":"d.calendar"' "$OUT")" '"on":true'
jrun trwala-fix-gmail 11 fix gmail --json
has "krok Gmaila odmawia bez zgody" "$(cat "$OUT")" '"reason":"consent"'
check "robocze ekstrakty Gmaila nie wróciły" [ ! -e "$SB/home/.modular-context/setup/scan/gmail" ]

# ─────────────────────────────────────────────────────────
t_begin "Tekst dla człowieka (check bez --json) i --events"
sb_new tekst
out=$(eng check --phase bootstrap 2>&1); rc=$?
eq "check tekstowy: kod 3" "$rc" "3"
has "wiersz z ptaszkiem" "$out" "✓ This Mac"
has "czas i hasło przy braku" "$out" "Not installed. About 5–15 min. Needs your Mac password."
sb_new events; sb_clt; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
eng fix brew --events "$SB/zdarzenia.ndjson" > "$SB/ekran.txt" 2>&1; rc=$?
eq "fix z --events: kod 0" "$rc" "0"
check "--events: poprawny NDJSON" json_lines_ok "$SB/zdarzenia.ndjson"
eq "--events: end.exit = 0" "$(end_exit "$SB/zdarzenia.ndjson")" "0"
has "ekran: polecenie i wynik dla człowieka" "$(cat "$SB/ekran.txt")" '$ sudo -v'
has "ekran: ✓ done" "$(cat "$SB/ekran.txt")" "✓ Done"

# ─────────────────────────────────────────────────────────
t_begin "Runda poprawek B1+M1: prawdziwe skrypty E3 (bez bitu wykonywalności), vault z apostrofem"
sb_new e3-prawdziwe; sb_until app; sb_app; sb_all_consents
E3SRC=$(cd "$ENABLER/vault" && pwd)
if [ -f "$E3SRC/zaloz-vault.sh" ] && [ -x /usr/bin/python3 ] && [ -x /usr/bin/git ]; then
  # kopia skryptów E3 celowo z trybem 644: tak leżą w git i tak trafią do pobranego repo
  mkdir -p "$SB/e3"; cp -R "$E3SRC/." "$SB/e3/"; find "$SB/e3" -name '*.sh' -exec chmod 644 {} +
  check "kopia E3: zaloz-vault.sh bez bitu x" [ ! -x "$SB/e3/zaloz-vault.sh" ]
  mkdir -p "$SB/wtyczka"; for f in main.js styles.css manifest.json mcp-server.js; do echo "// $f" > "$SB/wtyczka/$f"; done
  printf '{"id":"modular-context","name":"modular-context","version":"0.0.1"}\n' > "$SB/wtyczka/manifest.json"
  XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos MO_SETUP_VAULT_DIR="$SB/e3" MO_SETUP_PLUGIN_SRC="$SB/wtyczka"
        MO_PYTHON=/usr/bin/python3 MO_GIT=/usr/bin/git GIT_CONFIG_NOSYSTEM=1)
  V="$SB/home/Vaults/Alex's vault"
  eng config set vault.path "~/Vaults/Alex's vault" >/dev/null 2>&1
  eq "config: ścieżka z apostrofem przyjęta" "$(eng config get vault.path)" "$V"
  jrun e3-plan 0 plan --json --only vault
  has "plan: skrypt przez /bin/bash, apostrof jako '\\''" "$(cat "$OUT")" "/bin/bash $SB/e3/zaloz-vault.sh --cel ~/'Vaults/Alex'\\\\''s vault' --tryb nowy"
  jrun e3-obsidian 0 fix obsidian --json
  jrun e3-vault 0 fix vault --json
  check "vault założony mimo trybu 644 skryptów" [ -f "$V/CLAUDE.md" ]
  check "obsidian.json zna vault z apostrofem" grep -qF "Alex's vault" "$SB/home/Library/Application Support/obsidian/obsidian.json"
  check "vault bez zdalnego repo" [ -z "$(/usr/bin/git -C "$V" remote 2>/dev/null)" ]
  jrun e3-plugin 0 fix plugin --json
  check "wtyczka w vaulcie z apostrofem" [ -f "$V/.obsidian/plugins/modular-context/mcp-server.js" ]
  jrun e3-perms 0 fix claude-perms --json
  check "pozwolenia w vaulcie z apostrofem" [ -f "$V/.claude/settings.json" ]
  jrun e3-check 0 check --json --only obsidian,vault,plugin,claude-perms
  c0=$(nlines)
  jrun e3-drugi 0 fix vault plugin claude-perms --json
  eq "drugi przebieg: nic do zrobienia" "$(sed -n "$((c0+1)),\$p" "$SB/calls.log" | grep -c '^CHANGE')" "0"
  jrun e3-undo 0 undo plugin vault --json
  hasnt "undo z apostrofem: bez błędu składni" "$(cat "$OUT" "$SB/e3-undo.err")" "unexpected EOF"
  hasnt "undo: vault wyrejestrowany" "$(cat "$SB/home/Library/Application Support/obsidian/obsidian.json")" "Alex's vault"
  check "undo: notatki zostają" [ -f "$V/CLAUDE.md" ]
else
  bad "brak skryptów E3 albo /usr/bin/python3, /usr/bin/git: test B1 niewykonany"
fi
t_begin "M1: apostrof w repo.dir: polecenie się wykonuje i nie wykonuje wstrzyknięcia"
sb_new apostrof-repo; sb_until repo; sb_all_consents
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
eng config set repo.dir "~/it's \$(touch pwn) \`touch pwn2\`" >/dev/null 2>&1
jrun repo-apostrof 0 fix repo --json
has "repo: gh repo clone z cytowaniem" "$(calls)" "CHANGE gh repo clone demo/modularos $SB/home/it's \$(touch pwn) \`touch pwn2\`"
check "bez wstrzyknięcia (pwn, pwn2)" [ ! -e "$SB/home/pwn" ] && [ ! -e "$SB/pwn" ] && [ ! -e "$SB/home/pwn2" ]

# ─────────────────────────────────────────────────────────
t_begin "M2: rejestr nie zapisuje rzeczy zastanych"
sb_new m2-clt; sb_clt; st clt_unselected; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun m2-clt-check 3 check --json --only clt
eq "CLT są, xcode-select -p zawodzi: broken" "$(step_state "$OUT" clt)" "broken"
jrun m2-clt-fix 0 fix clt --json
has "fix clt: tylko --switch" "$(calls)" "CHANGE sudo xcode-select --switch /Library/Developer/CommandLineTools"
hasnt "fix clt: bez instalacji" "$(calls)" "softwareupdate -i"
has "done: ledger false" "$(grep '"ev":"done"' "$OUT")" '"ledger":false'
jrun m2-clt-ledger 0 ledger --json
hasnt "rejestr bez CLT" "$(cat "$OUT")" '"id":"clt"'
jrun m2-clt-undo 0 undo clt --json
hasnt "undo clt: żadnego rm -rf" "$(calls)" "rm -rf /Library/Developer/CommandLineTools"
check "CLT nietknięte" [ -x "$SB/root/Library/Developer/CommandLineTools/usr/bin/git" ]
sb_new m2-node-brew; sb_until packages; sb_pkgs; st node_version 20.11.0; mkdir -p "$SB/root/opt/homebrew/Cellar/node/20.11.0"; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun m2-node-fix 0 fix packages --json
has "node 20 z Homebrew: brew install node" "$(calls)" "CHANGE brew install node"
jrun m2-node-ledger 0 ledger --json
hasnt "rejestr bez node (tylko podniesiony)" "$(cat "$OUT")" "Homebrew package: node"
jrun m2-node-undo 0 undo packages --json
hasnt "undo packages: brew uninstall node nie pada" "$(calls)" "brew uninstall node"
sb_new m2-node-obcy; sb_until packages; sb_pkgs; st node_version 20.11.0; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun m2-node-obcy-fix 0 fix packages --json
jrun m2-node-obcy-ledger 0 ledger --json
has "node 20 spoza Homebrew: nowy node z Homebrew w rejestrze" "$(cat "$OUT")" '"what":"Homebrew package: node","undo":"brew uninstall node"'
sb_new m2-app; sb_until app; sb_app 0000000000aa; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun m2-app-check 3 check --json --only app
eq "aplikacja ze starszej wersji: outdated" "$(step_state "$OUT" app)" "outdated"
jrun m2-app-fix 0 fix app --json
jrun m2-app-ledger 0 ledger --json
hasnt "rejestr bez aplikacji zastanej" "$(cat "$OUT")" '"id":"app"'

# ─────────────────────────────────────────────────────────
t_begin "M3: run szanuje „off” i wykonuje tylko pokazany plan"
sb_new m3; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
eng consent set t.claude off >/dev/null 2>&1
printf '\n' | eng run --phase bootstrap > "$SB/m3.txt" 2>&1; rc=$?
eq "run z t.claude off: kod 0" "$rc" "0"
M3=$(cat "$SB/m3.txt")
has "ekran: Claude Code wyłączony" "$M3" "Skipped. You turned this off."
has "plan: Claude Code pominięty" "$M3" "    (skipped: you turned this off)"
hasnt "plan: bez instalatora Claude Code" "$M3" "claude.ai/install.sh"
hasnt "wywołania: bez instalatora Claude Code" "$(calls)" "claude.ai/install.sh"
hasnt "wywołania: bez claude auth login" "$(calls)" "claude auth login"
check "Claude Code nie zainstalowany" [ ! -e "$SB/home/.local/bin/claude" ]
hasnt "~/.zprofile bez wiersza Claude Code" "$(cat "$SB/home/.zprofile" 2>/dev/null)" ".local/bin"
has "koniec: pominięte nazwane" "$M3" "Skipped, because you turned them off: Claude Code, Signed in to Claude."
has "reszta przeszła: aplikacja otwarta" "$(calls)" "CHANGE open $SB/root/Applications/moduleONE.app"
jrun m3-zgody 0 consent list --json
has "t.claude zostaje off" "$(grep '"id":"t.claude"' "$OUT")" '"on":false'
has "pozostałe zgody zapisane przez instalator" "$(grep '"id":"t.tools"' "$OUT")" '"on":true'
sb_new m3-admin; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
eng consent set t.admin off >/dev/null 2>&1
printf '\n' | eng run --phase bootstrap > "$SB/m3a.txt" 2>&1; rc=$?
eq "run z t.admin off: kod 0" "$rc" "0"
M3A=$(cat "$SB/m3a.txt")
has "plan: krok zależny pominięty z powodem" "$M3A" "    (skipped: it needs Homebrew, which you turned off)"
hasnt "bez prośby o hasło" "$M3A" "macOS asks for your Mac password"
eq "wywołania: zero sudo" "$(grep -c '^CHANGE sudo' "$SB/calls.log")" "0"
hasnt "wywołania: bez instalatora Homebrew" "$(calls)" "Homebrew/install"
has "Claude Code (włączony) zainstalowany" "$(calls)" "claude.ai/install.sh"
has "koniec: gotowe poza pominiętymi" "$M3A" "This Mac is ready, apart from the skipped steps."

# ─────────────────────────────────────────────────────────
t_begin "Minory: --dry-run kroków aplikacji daje 0, bezpiecznik odrzuca .."
sb_new minory; sb_all_consents
for id in daemon hooks plugin-on fda; do jrun "dry-$id" 0 fix "$id" --dry-run --json; done
eq "dry-run kroków aplikacji: zero zmian" "$(changes)" "0"
out=$(env -i HOME="$SB/home" PATH=/usr/bin:/bin MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_ROOT="/private/tmp/../../Users" /bin/bash "$ENGINE" version 2>&1); rc=$?
eq "bezpiecznik: MO_SETUP_ROOT z .. → 2" "$rc" "2"
has "bezpiecznik: komunikat o .." "$out" "has . or .. in it"
out=$(env -i HOME="/private/tmp/../Users/nikt" PATH=/usr/bin:/bin MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_ROOT="$SB/root" /bin/bash "$ENGINE" version 2>&1); rc=$?
eq "bezpiecznik: HOME z .. → 2" "$rc" "2"

# ─────────────────────────────────────────────────────────
# Etap 2, tor REPO (kontrakt WP-ENABLER etap 2, §4 i §6): K-1…K-7 i D-8.
# Każdy blok to test „przed → po”: na silniku sprzed etapu 2 te asercje padają.

t_begin "K-1/K-3 źródło wtyczki z bundla i stany kroku plugin"
sb_new k3; sb_until app; sb_app; sb_all_consents
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
eng fix obsidian >/dev/null 2>&1
eng config set vault.path "~/Vaults/K3" >/dev/null 2>&1
eng fix vault >/dev/null 2>&1
V3="$SB/home/Vaults/K3"
BUN="$SB/bundel/Contents/Resources/enabler"; mkdir -p "$BUN/bin" "$BUN/plugin"; cp "$ENGINE" "$BUN/bin/modularos-setup"
for f in main.js styles.css manifest.json mcp-server.js; do echo "// v2 $f" > "$BUN/plugin/$f"; done
ENG_PATH="$BUN/bin/modularos-setup"
jrun k3-brak 3 check --json --only plugin
eq "plugin: brak w vaulcie → missing" "$(step_state "$OUT" plugin)" "missing"
jrun k3-plan 0 plan --json --only plugin
has "plan: źródło z bundla (<silnik>/../plugin)" "$(cat "$OUT")" "--zrodlo $BUN/plugin"
jrun k3-fix 0 fix plugin --json
jrun k3-ok 0 check --json --only plugin
eq "cztery pliki identyczne ze źródłem i wpis na liście → ok" "$(step_state "$OUT" plugin)" "ok"
echo "// zmieniony" > "$V3/.obsidian/plugins/modular-context/main.js"
jrun k3-inna 3 check --json --only plugin
eq "plik różny od źródła → outdated" "$(step_state "$OUT" plugin)" "outdated"
has "outdated: zdanie" "$(cat "$OUT")" "Your vault has a different version of the plugin."
jrun k3-fix2 0 fix plugin --json
jrun k3-ok2 0 check --json --only plugin
eq "po naprawie znów ok" "$(step_state "$OUT" plugin)" "ok"
rm -f "$BUN/plugin/mcp-server.js"
jrun k3-niepelne 3 check --json --only plugin
eq "bundel bez czterech plików i repo bez wtyczki → broken" "$(step_state "$OUT" plugin)" "broken"
c0=$(changes)
jrun k3-niepelne-fix 12 fix plugin --json
eq "broken: naprawa niczego nie uruchamia" "$(changes)" "$c0"
mkdir -p "$SB/home/modularos/core/packages/plugin"; for f in main.js styles.css manifest.json mcp-server.js; do echo "// repo $f" > "$SB/home/modularos/core/packages/plugin/$f"; done
jrun k3-repo 0 plan --json --only plugin
has "bundel niepełny → źródło z repo (core/packages/plugin)" "$(cat "$OUT")" "--zrodlo ~/modularos/core/packages/plugin"
ENG_PATH=""
# D-10: wtyczka z wydania z kontami Google w vaulcie
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos MO_SETUP_PLUGIN_SRC="$SB/home/modularos/core/packages/plugin")
echo '{"accounts":{}}' > "$V3/.obsidian/plugins/modular-context/data.json"
mkdir -p "$SB/home/.modular-context/mcp-google"; echo '{"accounts":[{"email":"a@example.invalid"}],"primary":0}' > "$SB/home/.modular-context/mcp-google/accounts-index.json"
jrun k3-google 3 check --json --only plugin
eq "D-10: data.json i konto Google → waiting" "$(step_state "$OUT" plugin)" "waiting"
has "D-10: fixer human" "$(grep '"id":"plugin"' "$OUT")" '"fixer":"human"'
c0=$(changes); dj=$(md5 -q "$V3/.obsidian/plugins/modular-context/main.js")
jrun k3-google-fix 10 fix plugin --json
eq "D-10: wtyczka nietknięta (zero zmian)" "$(changes)" "$c0"
eq "D-10: main.js bez zmian" "$(md5 -q "$V3/.obsidian/plugins/modular-context/main.js")" "$dj"
has "D-10: odsyła do planu B" "$(cat "$OUT")" "follow Plan B in INSTALL.md"
echo '{"accounts":[],"primary":0}' > "$SB/home/.modular-context/mcp-google/accounts-index.json"
jrun k3-bez-kont 3 check --json --only plugin
eq "bez kont Google: zwykłe outdated" "$(step_state "$OUT" plugin)" "outdated"
# Never a downgrade: with versions in both manifests, only a higher version in modularOS makes the plugin outdated.
PS3="$SB/home/modularos/core/packages/plugin"; PD3="$V3/.obsidian/plugins/modular-context"
printf '{"id":"modular-context","version":"2.6.0"}\n' > "$PS3/manifest.json"
printf '{"id":"modular-context","version":"2.7.0"}\n' > "$PD3/manifest.json"
jrun k3-nowsza 0 check --json --only plugin
eq "wersje: w vaulcie nowsza (2.7.0 > 2.6.0) → ok" "$(step_state "$OUT" plugin)" "ok"
has "wersje: nowsza — zdanie" "$(cat "$OUT")" "Your vault has plugin 2.7.0, newer than the copy in modularOS (2.6.0)."
printf '{"id":"modular-context","version":"2.6.0"}\n' > "$PD3/manifest.json"
jrun k3-rowna 0 check --json --only plugin
eq "wersje: ta sama wersja, inne bajty → ok" "$(step_state "$OUT" plugin)" "ok"
printf '{"id":"modular-context","version":"2.5.0"}\n' > "$PD3/manifest.json"
jrun k3-starsza 3 check --json --only plugin
eq "wersje: w vaulcie starsza → outdated" "$(step_state "$OUT" plugin)" "outdated"
has "wersje: starsza — zdanie" "$(cat "$OUT")" "Your vault has an older version of the plugin (2.5.0; modularOS has 2.6.0)."
printf '{"id":"modular-context","version":"2.6.0"}\n' > "$PD3/manifest.json"; rm -f "$PD3/mcp-server.js"
jrun k3-brak-pliku 3 check --json --only plugin
eq "wersje: ta sama wersja bez mcp-server.js → missing" "$(step_state "$OUT" plugin)" "missing"
# What Fix copies at each version (only missing files at the same version, nothing from an older copy) is tested on
# the real wtyczka.sh in enabler/vault/test/test-vault.sh; here wtyczka.sh is a stand-in.

t_begin "K-4 aplikacja: ~/Applications najpierw, cudza kopia w /Applications nie jest nasza"
sb_new k4; sb_until app; sb_app; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
echo "Example Local Signing" > "$SB/root/Applications/moduleONE.app/Contents/stub-authority"
jrun aplikacja-check 3 check --json --only app
eq "cudza kopia: missing" "$(step_state "$OUT" app)" "missing"
has "cudza kopia: zdanie z planu" "$(cat "$OUT")" "Another copy of modularOS belongs to a different user of this Mac. Yours will go to ~/Applications."
jrun aplikacja-plan 0 plan --json --only app
has "plan: zbuduj.sh przez /bin/bash z --cel ~/Applications" "$(cat "$OUT")" '"sh":"/bin/bash ~/modularos/scripts/zbuduj.sh --instaluj --cel ~/Applications"'
jrun aplikacja-fix 0 fix app --json
check "nasza kopia w ~/Applications" [ -f "$SB/home/Applications/moduleONE.app/Contents/Resources/BUILDINFO.json" ]
eq "cudza kopia nietknięta" "$(cat "$SB/root/Applications/moduleONE.app/Contents/stub-authority")" "Example Local Signing"
jrun aplikacja-po 0 check --json --only app
has "po naprawie: ok w ~/Applications" "$(cat "$OUT")" '"state":"ok","level":"ok","detail":"Installed in ~/Applications."'
jrun aplikacja-ledger 0 ledger --json
has "rejestr: odinstaluj.sh przez /bin/bash z --cel" "$(cat "$OUT")" '"undo":"/bin/bash ~/modularos/scripts/odinstaluj.sh --cel ~/Applications"'
# R-4: konto testowe na prawdziwym Macu, pełny przebieg instalatora
sb_new aplikacja-run; sb_until claude; sb_app; echo "Example Local Signing" > "$SB/root/Applications/moduleONE.app/Contents/stub-authority"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
printf '\n' | eng run --phase bootstrap > "$SB/aplikacja-run.txt" 2>&1; rc=$?
eq "R-4 run: kod 0" "$rc" "0"
has "R-4 plan: --cel ~/Applications" "$(cat "$SB/aplikacja-run.txt")" '$ /bin/bash ~/modularos/scripts/zbuduj.sh --instaluj --cel ~/Applications'
has "R-4: zbuduj.sh z --cel ~/Applications" "$(calls)" "CHANGE zbuduj.sh --instaluj --cel $SB/home/Applications"
has "R-4: otwiera własną kopię" "$(calls)" "CHANGE open $SB/home/Applications/moduleONE.app"
hasnt "R-4: nie otwiera cudzej aplikacji" "$(calls)" "CHANGE open $SB/root/Applications/moduleONE.app"
# obie kopie nasze: ~/Applications wygrywa
sb_new aplikacja-obie; sb_until app; sb_app; mkdir -p "$SB/home/Applications"; cp -R "$SB/root/Applications/moduleONE.app" "$SB/home/Applications/"
jrun aplikacja-obie 0 check --json --only app
has "obie nasze: ~/Applications najpierw" "$(cat "$OUT")" '"detail":"Installed in ~/Applications."'
# /Applications bez prawa zapisu
sb_new aplikacja-ro; sb_until app; sb_all_consents; mkdir -p "$SB/root/Applications"; chmod 555 "$SB/root/Applications"; XENV=(MO_REPO=demo/modularos)
jrun aplikacja-ro 0 plan --json --only app
has "/Applications tylko do odczytu → --cel ~/Applications" "$(cat "$OUT")" "zbuduj.sh --instaluj --cel ~/Applications"
chmod 755 "$SB/root/Applications"
# zbuduj.sh kończy się 3, bo aplikacja działa → 10 i wait click
sb_new aplikacja-dziala; sb_until app; sb_app 0000000000aa; sb_all_consents; st app_running; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun aplikacja-dziala 10 fix app --json
has "działa: wait click ze zdaniem z planu" "$(cat "$OUT")" '"ev":"wait","id":"app","for":"click","hint":"Quit modularOS from its menu bar icon, then try again."'
unst app_running
jrun aplikacja-dziala-po 0 fix app --json
# nasza kopia z inną tożsamością tego konta: przebudowa tą samą tożsamością (strażnik podpisu)
sb_new aplikacja-toz; sb_until app; sb_app 0000000000aa; echo "Example Local Signing" > "$SB/root/Applications/moduleONE.app/Contents/stub-authority"
printf '  1) ABCDEF "Example Local Signing"\n' > "$SB/stan/identities"; sb_all_consents; XENV=(MO_REPO=demo/modularos)
jrun aplikacja-toz 0 plan --json --only app
has "nasza kopia z inną tożsamością: --tozsamosc" "$(cat "$OUT")" "zbuduj.sh --instaluj --tozsamosc 'Example Local Signing'"
hasnt "nasza kopia w /Applications: bez --cel" "$(cat "$OUT")" "--cel"

t_begin "K-5 vault założony dopiero bez znacznika i z commitem albo budowniczym; rejestracja przez --sprawdz"
sb_new k5; sb_until app; sb_app; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
eng fix obsidian >/dev/null 2>&1
V5="$SB/home/Vaults/K5"; mkdir -p "$V5"; echo "# moje" > "$V5/CLAUDE.md"
eng config set vault.path "$V5" >/dev/null 2>&1
jrun k5-sam-claude 3 check --json --only vault
has "sam CLAUDE.md bez commita i budowniczego: nie założony" "$(cat "$OUT")" '"id":"vault","phase":"app","order":140,"title":"Your vault","state":"missing","level":"warn","detail":"Not created yet."'
jrun k5-plan 0 plan --json --only vault
has "plan: istniejący folder → tryb istniejacy (nic nie nadpisuje)" "$(cat "$OUT")" "zaloz-vault.sh --cel ~/Vaults/K5 --tryb istniejacy"
mkdir -p "$V5/.git/refs/heads"; echo "ref: refs/heads/main" > "$V5/.git/HEAD"; echo abcdef1234567890abcdef1234567890abcdef12 > "$V5/.git/refs/heads/main"
jrun k5-commit 3 check --json --only vault
has "CLAUDE.md i pierwszy commit: założony, czeka na rejestrację" "$(cat "$OUT")" '"detail":"Not added to Obsidian yet."'
has "rejestracja sprawdzana skryptem (--sprawdz)" "$(calls)" "READ zarejestruj-vault.sh --vault $V5 --sprawdz"
: > "$V5/.modularos-setup-incomplete"
jrun k5-znacznik 3 check --json --only vault
has "znacznik niedokończonej instalacji: nie założony" "$(cat "$OUT")" '"detail":"Started earlier but not finished. Press Fix to finish it."'
jrun k5-znacznik-plan 0 plan --json --only vault
has "znacznik: plan dokańcza w trybie nowy" "$(cat "$OUT")" "zaloz-vault.sh --cel ~/Vaults/K5 --tryb nowy"
rm -f "$V5/.modularos-setup-incomplete"
check "brak obsidian.json przed naprawą" [ ! -e "$SB/home/Library/Application Support/obsidian/obsidian.json" ]
jrun k5-fix 0 fix vault --json
jrun k5-ok 0 check --json --only vault
eq "po rejestracji: ok" "$(step_state "$OUT" vault)" "ok"
# claude-perms: istniejący plik vaulta nigdy nie jest nadpisany
mkdir -p "$V5/.claude"; printf '{"permissions":{"allow":["Read"]}}\n' > "$V5/.claude/settings.json"; sv=$(md5 -q "$V5/.claude/settings.json")
jrun k5-wlasne 0 check --json --only claude-perms
has "własne ustawienia vaulta: ok ze zdaniem z planu" "$(cat "$OUT")" '"state":"ok","level":"ok","detail":"Your vault has its own Claude settings. modularOS left them as they are."'
jrun k5-wlasne-fix 0 fix claude-perms --json
eq "własne ustawienia: plik bajt w bajt" "$(md5 -q "$V5/.claude/settings.json")" "$sv"
printf '{"permissions":{"defaultMode":"bypassPermissions"}}\n' > "$V5/.claude/settings.json"; sv=$(md5 -q "$V5/.claude/settings.json")
jrun k5-bypass 3 check --json --only claude-perms
eq "tryb pomijania w vaulcie: broken" "$(step_state "$OUT" claude-perms)" "broken"
jrun k5-bypass-fix 10 fix claude-perms --json
has "tryb pomijania w vaulcie: prośba do człowieka" "$(cat "$OUT")" "Remove the bypassPermissions line from .claude/settings.json in your vault."
eq "tryb pomijania w vaulcie: plik nietknięty" "$(md5 -q "$V5/.claude/settings.json")" "$sv"
# prawdziwe skrypty E3: wpis w obsidian.json rozpoznaje skrypt, nie wystąpienie napisu
if [ -x /usr/bin/python3 ] && [ -x /usr/bin/git ]; then
  sb_new k5-e3; sb_until app; sb_app; sb_all_consents
  mkdir -p "$SB/e3"; cp -R "$ENABLER/vault/." "$SB/e3/"
  XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos MO_SETUP_VAULT_DIR="$SB/e3" MO_PYTHON=/usr/bin/python3 MO_GIT=/usr/bin/git GIT_CONFIG_NOSYSTEM=1)
  eng fix obsidian >/dev/null 2>&1; eng config set vault.path "~/Vaults/E3" >/dev/null 2>&1
  OJ="$SB/home/Library/Application Support/obsidian/obsidian.json"
  check "Obsidian nigdy nie startował: brak obsidian.json" [ ! -e "$OJ" ]
  jrun k5-e3-fix 0 fix vault --json
  check "brak obsidian.json nie jest błędem: plik powstał" [ -f "$OJ" ]
  jrun k5-e3-ok 0 check --json --only vault
  eq "prawdziwe skrypty: vault ok" "$(step_state "$OUT" vault)" "ok"
  cp "$OJ" "$SB/oj.kopia"; printf '{"vaults":{},"lastOpened":"%s"}' "$SB/home/Vaults/E3" > "$OJ"
  jrun k5-e3-napis 3 check --json --only vault
  has "ścieżka w innym polu obsidian.json to nie rejestracja" "$(cat "$OUT")" '"detail":"Not added to Obsidian yet."'
  cp "$SB/oj.kopia" "$OJ"
  jrun k5-e3-undo 0 undo vault --json
  check "cofnięcie usuwa plik, którego wcześniej nie było (odsunięty do kopii)" [ ! -e "$OJ" ]
  check "kopia created-later.json w ~/modularOS-kopie" ls "$SB/home/modularOS-kopie/"obsidian-json-*/created-later.json
else
  bad "brak /usr/bin/python3 albo /usr/bin/git: test K-5 na prawdziwych skryptach niewykonany"
fi

t_begin "K-6 repo: dostęp bez logowania, git pull --ff-only, gałąź"
sb_new k6; sb_until gh-login; sb_all_consents; st repo_public; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun kod-check 3 check --json --only gh-login,repo
eq "kod publiczny: gh-login off" "$(step_state "$OUT" gh-login)" "off"
has "gh-login: zdanie z planu" "$(cat "$OUT")" '"detail":"Not needed. The source code is public."'
eq "repo nie czeka na logowanie (spełniona zależność)" "$(step_state "$OUT" repo)" "missing"
has "dostęp sprawdzany git ls-remote" "$(calls)" "READ git ls-remote --heads https://github.com/demo/modularos.git"
jrun kod-plan 0 plan --json --only repo
has "klon bez logowania: git clone" "$(cat "$OUT")" '"sh":"git clone https://github.com/demo/modularos.git ~/modularos"'
jrun kod-fix 0 fix repo --json
has "git clone wykonany" "$(calls)" "CHANGE git clone https://github.com/demo/modularos.git $SB/home/modularos"
hasnt "bez gh repo clone" "$(calls)" "gh repo clone"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos MO_REPO_BRANCH=feat/proba)
rm -rf "$SB/home/modularos"
jrun kod-galaz 0 plan --json --only repo
has "MO_REPO_BRANCH: git clone --branch" "$(cat "$OUT")" '"sh":"git clone --branch feat/proba https://github.com/demo/modularos.git ~/modularos"'
unst repo_public; st gh_logged
jrun kod-galaz-gh 0 plan --json --only repo
has "MO_REPO_BRANCH bez dostępu publicznego: gh repo clone -- --branch" "$(cat "$OUT")" '"sh":"gh repo clone demo/modularos ~/modularos -- --branch feat/proba"'
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
eng config set repo.branch feat/inna >/dev/null 2>&1
eq "config repo.branch" "$(eng config get repo.branch)" "feat/inna"
eng config set repo.branch -zla >/dev/null 2>&1; eq "config repo.branch zła nazwa → 2" "$?" "2"
eng config set repo.branch 'a..b' >/dev/null 2>&1; eq "config repo.branch z .. → 2" "$?" "2"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos MO_REPO_BRANCH=feat/proba)
eq "MO_REPO_BRANCH wygrywa z config" "$(eng config get repo.branch)" "feat/proba"
# bez narzędzi Apple: ani git ls-remote, ani git
sb_new kod-bez-clt; st repo_public; XENV=(MO_REPO=demo/modularos)
jrun kod-bez-clt 3 check --json --phase all
eq "bez CLT: zero wywołań git (także ls-remote)" "$(grep -cE '^(READ|CHANGE) git( |$)' "$SB/calls.log")" "0"
# bez gita (czysty Mac, start przez curl), kod publiczny: dostęp sprawdza systemowy curl, plan bez logowania do GitHuba
jrun kod-bez-clt-gh 0 check --json --only gh-login
eq "bez CLT, kod publiczny: gh-login off" "$(step_state "$OUT" gh-login)" "off"
has "bez CLT: dostęp sprawdzany curl (info/refs)" "$(calls)" "READ curl https://github.com/demo/modularos.git/info/refs?service=git-upload-pack"
jrun kod-bez-clt-plan 0 plan --json --only repo
has "bez CLT, kod publiczny: plan git clone" "$(cat "$OUT")" '"sh":"git clone https://github.com/demo/modularos.git ~/modularos"'
hasnt "bez CLT, kod publiczny: plan bez gh repo clone" "$(cat "$OUT")" "gh repo clone"
sb_new kod-bez-clt-pryw; XENV=(MO_REPO=demo/modularos)
jrun kod-bez-clt-pryw 3 check --json --only gh-login
eq "bez CLT, kod prywatny (401): gh-login czeka na logowanie" "$(step_state "$OUT" gh-login)" "blocked"
# run na Macu z kodem publicznym: bez logowania do GitHuba
sb_new kod-run; st repo_public; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
printf '\n' | eng run --phase bootstrap > "$SB/kod-run.txt" 2>&1; rc=$?
eq "run, kod publiczny: kod 0" "$rc" "0"
hasnt "run: bez gh auth login" "$(calls)" "gh auth login"
hasnt "run: logowanie do GitHuba nie jest „wyłączone przez człowieka”" "$(cat "$SB/kod-run.txt")" "Signed in to GitHub, which you turned off"
has "run: klon przez git clone" "$(calls)" "CHANGE git clone https://github.com/demo/modularos.git $SB/home/modularos"
# istniejący kod: ta sama linia aktualizuje (git pull --ff-only), aplikacja przebudowana tylko przy nowym kodzie
sb_new kod-pull; sb_until app; sb_app; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun kod-pull-fix 0 fix repo --json
eq "fix repo przy gotowym kodzie: bez pull (idempotentny)" "$(grep -c 'pull --ff-only' "$SB/calls.log")" "0"
printf '\n' | eng run --phase bootstrap > "$SB/kod-pull.txt" 2>&1; rc=$?
eq "run z gotowym kodem: kod 0" "$rc" "0"
has "run: plan pokazuje aktualizację" "$(cat "$SB/kod-pull.txt")" '$ git -C ~/modularos pull --ff-only'
has "run: git pull --ff-only wykonany" "$(calls)" "CHANGE git -C $SB/home/modularos pull --ff-only"
hasnt "run: kod bez zmian → bez przebudowy" "$(calls)" "CHANGE zbuduj.sh"
echo 1111111111111111111111111111111111111111 > "$SB/stan/new_head"
printf '\n' | eng run --phase bootstrap > "$SB/kod-pull2.txt" 2>&1; rc=$?
eq "run z nowym kodem: kod 0" "$rc" "0"
has "run: nowy kod → przebudowa aplikacji" "$(calls)" "CHANGE zbuduj.sh --instaluj"
c0=$(grep -c 'pull --ff-only' "$SB/calls.log")
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos MO_SETUP_REEXEC=1)
printf '\n' | eng run --phase bootstrap > /dev/null 2>&1
eq "po przejęciu przez silnik z repo: bez drugiego pull" "$(grep -c 'pull --ff-only' "$SB/calls.log")" "$c0"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos); st pull_fail
printf '\n' | eng run --phase bootstrap > "$SB/kod-pull3.txt" 2>&1; rc=$?
eq "nieudany pull: run staje z kodem 20" "$rc" "20"
has "nieudany pull: zdanie, jak wznowić" "$(cat "$SB/kod-pull3.txt")" "Run the same line again to continue"

t_begin "K-7 undo clt i undo brew bez terminala przechodzą do Terminala (kod 10)"
sb_new k7; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
eng fix clt >/dev/null 2>&1; eng fix brew >/dev/null 2>&1
XENV=()
c0=$(changes)
jrun k7-clt 10 undo clt --json
has "undo clt: polecenie z dry:true" "$(cat "$OUT")" '"ev":"cmd","id":"clt","n":1,"sh":"sudo rm -rf /Library/Developer/CommandLineTools","sudo":true,"why":"Undo: Apple developer tools (Command Line Tools).","dry":true}'
has "undo clt: wait for password" "$(cat "$OUT")" '"ev":"wait","id":"clt","for":"password"'
has "undo clt: done reason terminal" "$(grep '"ev":"done"' "$OUT")" '"reason":"terminal"'
jrun k7-brew 10 undo brew --json
has "undo brew: done reason terminal" "$(grep '"ev":"done"' "$OUT")" '"reason":"terminal"'
eq "bez terminala: zero zmian" "$(changes)" "$c0"
jrun k7-ledger 0 ledger --json
has "rejestr nadal ma CLT" "$(cat "$OUT")" '"id":"clt"'
XENV=(MO_SETUP_ASSUME_TTY=1)
jrun k7-clt-tty 0 undo clt --json
has "w terminalu: cofnięcie wykonane" "$(calls)" "CHANGE sudo rm -rf /Library/Developer/CommandLineTools"

t_begin "K-2 builder prepare, builder stop, scan whatsapp"
sb_new k2; sb_until app; sb_app; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun k2-bez-vaulta 12 builder prepare --json
has "bez vaulta: reason deps" "$(cat "$OUT")" '"ev":"done","id":"builder","ok":false,"state":"blocked","code":0,"ms":0,"ledger":false,"reason":"deps"}'
eng fix obsidian >/dev/null 2>&1; eng config set vault.path "~/Vaults/K2" >/dev/null 2>&1; eng fix vault >/dev/null 2>&1
V2="$SB/home/Vaults/K2"
mkdir -p "$SB/home/Docs/Proj"; eng consent set d.files on --path "$SB/home/Docs/Proj" >/dev/null 2>&1
mkdir -p "$V2/_claude/budowniczy/stan"; : > "$V2/_claude/budowniczy/stan/STOP"
eng ledger --json > "$SB/ledger-przed.ndjson"
c0=$(changes)
jrun k2-sucho 0 builder prepare --json --dry-run
eq "--dry-run: zero zmian" "$(changes)" "$c0"
has "--dry-run: start cmd builder" "$(head -1 "$OUT")" '"ev":"start","cmd":"builder","engine":"1.1.0","dry":true'
has "--dry-run: polecenia z dry:true" "$(cat "$OUT")" '"ev":"cmd","id":"builder","n":1,"sh":"/bin/bash'
jrun k2-prep 0 builder prepare --json
has "prepare: budowniczy dokładany trybem istniejacy" "$(calls)" "CHANGE zaloz-vault.sh --cel $V2 --tryb istniejacy"
has "prepare: zgody do vaulta" "$(calls)" "CHANGE zgody-do-vaulta.sh --vault $V2"
has "prepare: spis plików przy zgodzie d.files" "$(calls)" "CHANGE inwentarz-plikow.sh --vault $V2 --out $SB/home/.modular-context/setup/scan"
has "prepare: zdarzenia scan-files" "$(cat "$OUT")" '"ev":"done","id":"scan-files","ok":true'
has "prepare: done builder" "$(cat "$OUT")" '"ev":"done","id":"builder","ok":true,"state":"ok"'
check "prepare: stary STOP usunięty" [ ! -e "$V2/_claude/budowniczy/stan/STOP" ]
eng ledger --json > "$SB/ledger-po.ndjson"
check "prepare: rejestr bez zmian (nic nie instaluje)" cmp -s "$SB/ledger-przed.ndjson" "$SB/ledger-po.ndjson"
jrun k2-stop 0 builder stop --json
check "stop: plik STOP w vaulcie" [ -f "$V2/_claude/budowniczy/stan/STOP" ]
jrun k2-check-all 3 check --json --phase all
hasnt "builder nie jest krokiem listy" "$(cat "$OUT")" '"id":"builder"'
hasnt "scan-files nie jest krokiem listy" "$(cat "$OUT")" '"id":"scan-'
jrun k2-zly 2 builder start --json
# scan whatsapp na prawdziwym ekstraktorze i syntetycznej bazie w piaskownicy
if [ -x /usr/bin/python3 ]; then
  sb_new k2-wa; sb_until app; sb_all_consents
  XENV=(MO_SETUP_VAULT_DIR="$ENABLER/vault" MO_PYTHON=/usr/bin/python3)
  jrun wa-bez-zgody 11 scan whatsapp --list --json
  has "bez zgody: reason consent" "$(cat "$OUT")" '"id":"scan-whatsapp","ok":false,"state":"off","code":0,"ms":0,"ledger":false,"reason":"consent"'
  eng consent set d.whatsapp on >/dev/null 2>&1
  jrun wa-brak 12 scan whatsapp --list --json
  WAD="$SB/home/Library/Group Containers/group.net.whatsapp.WhatsApp.shared"
  /usr/bin/python3 -I "$ENABLER/vault/test/fikstury/zrob_whatsapp.py" "$WAD" "$NOW" >/dev/null 2>&1
  jrun wa-lista 0 scan whatsapp --list --json
  has "lista: zdarzenie chat (name, last, count)" "$(cat "$OUT")" '{"v":1,"ev":"chat","name":"Work group","last":"'
  check "lista: co najmniej dwie rozmowy" [ "$(grep -c '"ev":"chat"' "$OUT")" -ge 2 ]
  WLOG=$(cat "$SB/home/.modular-context/setup/log/"*-scan-whatsapp.log)
  hasnt "log silnika bez nazw rozmów (Work group)" "$WLOG" "Work group"
  hasnt "log silnika bez nazw rozmów (Family)" "$WLOG" "Family"
  jrun wa-sucho 0 scan whatsapp --chat "Work group" --dry-run --json
  check "--dry-run: brak ekstraktu" [ ! -e "$SB/home/.modular-context/setup/scan/whatsapp" ]
  jrun wa-chat 0 scan whatsapp --chat "Work group" --days 30 --json
  check "ekstrakt w scan/whatsapp" [ -f "$SB/home/.modular-context/setup/scan/whatsapp/work-group.md" ]
  has "done scan-whatsapp" "$(cat "$OUT")" '"ev":"done","id":"scan-whatsapp","ok":true,"state":"ok"'
  WLOG=$(cat "$SB/home/.modular-context/setup/log/"*-scan-whatsapp.log)
  hasnt "log po ekstrakcie bez nazw rozmów" "$WLOG" "Work group"
  has "log: tylko liczba rozmów" "$WLOG" "--chats [1 chats] --days 30"
  jrun wa-nie-ma 22 scan whatsapp --chat "Nope" --json
  jrun wa-dni 2 scan whatsapp --chat x --days 0 --json
  jrun wa-oba 2 scan whatsapp --list --chat x --json
  chmod 000 "$WAD"
  jrun wa-odmowa 10 scan whatsapp --list --json
  has "odmowa macOS: wait for settings" "$(cat "$OUT")" '"ev":"wait","id":"scan-whatsapp","for":"settings"'
  chmod 755 "$WAD"
else
  bad "brak /usr/bin/python3: test scan whatsapp niewykonany"
fi

t_begin "python3 od 3.10, git z narzędzi Apple wystarcza"
sb_new d8; sb_until packages; sb_tool node git rg gh jq uv wget; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun d8-check 3 check --json --only packages
eq "Python 3.9 z narzędzi Apple: outdated" "$(step_state "$OUT" packages)" "outdated"
has "items: python3 outdated z wersją" "$(cat "$OUT")" '{"name":"python3","state":"outdated","version":"3.9.6"}'
has "zdanie o wersji" "$(cat "$OUT")" "Python 3.9.6 is too old; 3.10 or newer is needed."
jrun d8-fix 0 fix packages --json
eq "brew install python (tylko python)" "$(grep -cx 'CHANGE brew install python' "$SB/calls.log")" "1"
jrun d8-po 0 check --json --only packages
eq "po naprawie: ok" "$(step_state "$OUT" packages)" "ok"
jrun d8-ledger 0 ledger --json
has "rejestr: python z Homebrew" "$(cat "$OUT")" '"what":"Homebrew package: python","undo":"brew uninstall python"'
sb_new d8-git; sb_until packages; sb_tool python3 node rg gh jq uv wget
jrun d8-git 0 check --json --only packages
eq "git tylko z narzędzi Apple: packages ok" "$(step_state "$OUT" packages)" "ok"

t_begin "gh auth setup-git, sprzątanie po CLT, brew-path"
# gh auth setup-git w rejestrze z cofnięciem
sb_new u-gh; sb_until gh-login; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun u-gh-fix 0 fix gh-login --json
jrun u-gh-ledger 0 ledger --json
has "rejestr: gh auth setup-git" "$(cat "$OUT")" '"what":"Git uses your GitHub sign-in (~/.gitconfig)"'
check "~/.gitconfig ma pomocnika gh" grep -q 'gh auth git-credential' "$SB/home/.gitconfig"
jrun u-gh-undo 0 undo gh-login --json
has "cofnięcie: git config --unset-all tylko wpisu gh" "$(calls)" "CHANGE git config --global --unset-all credential.https://github.com.helper gh auth git-credential"
check "cofnięcie: pomocnik gh usunięty" sh -c "! grep -q 'gh auth git-credential' '$SB/home/.gitconfig'"
check "cofnięcie: kopia ~/.gitconfig" ls "$SB/home/modularOS-kopie/"gitconfig-*
has "cofnięcie: wylogowanie po kolei" "$(calls)" "CHANGE gh auth logout --hostname github.com"
sb_new u-gh2; sb_until gh-login; sb_all_consents; XENV=(MO_SETUP_ASSUME_TTY=1)
printf '[credential "https://github.com"]\n\thelper = !gh auth git-credential\n' > "$SB/home/.gitconfig"
jrun u-gh2-fix 0 fix gh-login --json
jrun u-gh2-ledger 0 ledger --json
hasnt "zastany pomocnik gh: bez wpisu" "$(cat "$OUT")" "Git uses your GitHub sign-in"
# znacznik CLT w /tmp sprzątany po nieudanej instalacji
sb_new u-clt; sb_all_consents; st su_fail; XENV=(MO_SETUP_ASSUME_TTY=1)
jrun u-clt 20 fix clt --json
eq "po nieudanym softwareupdate -i ostatnie polecenie sprząta znacznik" "$(grep '^CHANGE sudo' "$SB/calls.log" | tail -1)" "CHANGE sudo rm -f /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
has "sprzątanie widać w zdarzeniach" "$(cat "$OUT")" '"sh":"sudo rm -f /tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress","sudo":true,"why":"Clean up the download request.","dry":false'
# brew-path: wiersz shellenv w dowolnej formie, bez duplikatu
nf=0
for forma in 'eval $(/opt/homebrew/bin/brew shellenv)' 'eval "$(/opt/homebrew/bin/brew shellenv zsh)"' '  eval "$(brew shellenv)"'; do
  nf=$((nf+1)); sb_new "u-bp-$nf"; sb_until brew-path; sb_all_consents; printf '%s\n' "$forma" > "$SB/home/.zprofile"
  jrun u-bp 0 check --json --only brew-path
  eq "brew-path rozpoznaje: $forma" "$(step_state "$OUT" brew-path)" "ok"
  jrun u-bp-fix 0 fix brew-path --json
  eq "brew-path ($forma): bez duplikatu" "$(cat "$SB/home/.zprofile")" "$forma"
done
sb_new u-bp-zshrc; sb_until brew-path; printf 'eval "$(/opt/homebrew/bin/brew shellenv)"\n' > "$SB/home/.zshrc"
jrun u-bp-zshrc 0 check --json --only brew-path
has "brew-path w ~/.zshrc" "$(cat "$OUT")" '"detail":"Set in ~/.zshrc."'
sb_new u-bp-kom; sb_until brew-path; printf '# eval "$(/opt/homebrew/bin/brew shellenv)"\n' > "$SB/home/.zprofile"
jrun u-bp-kom 3 check --json --only brew-path
eq "wiersz w komentarzu się nie liczy" "$(step_state "$OUT" brew-path)" "missing"
# skrypty pakietu przez /bin/bash
sb_new u-bash; sb_until app; sb_all_consents; XENV=(MO_REPO=demo/modularos)
jrun u-bash 0 plan --json --only app
has "zbuduj.sh przez /bin/bash" "$(cat "$OUT")" '"sh":"/bin/bash ~/modularos/scripts/zbuduj.sh --instaluj"'
has "odinstaluj.sh przez /bin/bash (undo w wierszu)" "$(grep '"id":"app"' "$OUT" | head -1)" '"undo":"/bin/bash ~/modularos/scripts/odinstaluj.sh"'

# ─────────────────────────────────────────────────────────
# Wcięcie sprawdzane dwoma odczytami; każdy wynik = co najwyżej jedno zdanie, bez pytania
t_begin "wcięcie: jest / nie ma / klapa zamknięta / brak odczytu: zawsze dalej, bez pytania"
sb_new notch-jest; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "wcięcie jest: kod 0" "$rc" "0"
has "wcięcie jest: wiersz ✓" "$out" "MacBook Pro with a notch."
has "odczyt ekranu przez osascript (JavaScript)" "$(calls)" "READ osascript -l JavaScript"
sb_new notch-brak; st screen flat; st model "MacBook Air"; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
printf '\n' | eng run > "$SB/r.txt" 2>&1; rc=$?
eq "bez wcięcia: pełny przebieg, kod 0" "$rc" "0"
has "bez wcięcia: jedno zdanie ostrzeżenia" "$(cat "$SB/r.txt")" "MacBook Air, no notch. modularOS works the same; the widget sits at the top center of the screen instead."
eq "bez wcięcia: zdanie raz" "$(grep -c 'top center' "$SB/r.txt")" "1"
hasnt "bez wcięcia: bez pytania" "$(cat "$SB/r.txt")" "Install anyway"
has "bez wcięcia: aplikacja otwarta" "$(calls)" "CHANGE open $SB/root/Applications/moduleONE.app"
# Ścieżka piaskownicy (…/notch-brak/…) trafia do logów kroków; liczy się treść bez niej.
check "bez wcięcia: instalator nic nie zapisuje dla aplikacji" [ -z "$(find "$SB/home/.modular-context" -type f -exec cat {} + 2>/dev/null | sed "s#$SB##g" | grep -i notch)" ]
check "bez wcięcia: żaden plik stanu nie nazywa się notch" [ -z "$(find "$SB/home/.modular-context" -iname '*notch*' 2>/dev/null)" ]
sb_new notch-mini; st screen closed; st model "Mac mini"; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "Mac mini: kod 0" "$rc" "0"
has "Mac mini: na pewno bez wcięcia" "$out" "Mac mini, no notch. modularOS works the same; the widget sits at the top center"
sb_new notch-klapa; st screen closed; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "klapa zamknięta: kod 0" "$rc" "0"
has "klapa zamknięta: nie da się stwierdzić, jedno zdanie" "$out" "MacBook Pro, screen closed. If it has no notch, the widget sits at the top center of the screen instead."
sb_new notch-blad; st screen fail; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "osascript się nie udał (MacBook): kod 0" "$rc" "0"
hasnt "osascript się nie udał (MacBook): bez ostrzeżenia" "$out" "Screen"
sb_new notch-bez-narzedzi; rm -f "$SB/root/usr/bin/osascript" "$SB/root/usr/sbin/system_profiler"; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "bez obu narzędzi: kod 0" "$rc" "0"
hasnt "bez obu narzędzi: bez wiersza ekranu" "$out" "Screen"
sb_new notch-wisi; st screen hang; st model "Mac Studio"; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
t0=$(date +%s); out=$(eng run --dry-run < /dev/null 2>&1); rc=$?; t1=$(date +%s)
eq "osascript wisi: kod 0" "$rc" "0"
check "osascript wisi: limit 5 s (≤ 9 s całości)" [ $((t1 - t0)) -le 9 ]
has "osascript wisi: nazwa modelu wystarcza" "$out" "Mac Studio, no notch."
jrun notch-json 0 check --json --only mac
hasnt "check --json: bez odczytu wcięcia (JSON bez zmian)" "$(cat "$OUT")" "notch"

t_begin "Pięć zatrzymań na starcie: diagnoza, droga wyjścia, nic nie zmienione"
sb_new stop-intel; st arch x86_64; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(printf '\n' | eng run 2>&1); rc=$?
eq "Intel: kod 14" "$rc" "14"
has "Intel: droga" "$out" "There is no version for Intel Macs."
has "Intel: nic nie zmienione" "$out" "Nothing was changed on this Mac."
eq "Intel: zero zmian" "$(changes)" "0"
sb_new stop-macos; st macos 13.6; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(printf '\n' | eng run 2>&1); rc=$?
eq "macOS 13: kod 14" "$rc" "14"
has "macOS 13: diagnoza" "$out" "macOS 13.6 is too old. modularOS needs macOS 14 or newer."
has "macOS 13: droga" "$out" "Update in Apple menu › System Settings › General › Software Update, then paste the same line again."
sb_new stop-admin; st noadmin; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(printf '\n' | eng run 2>&1); rc=$?
eq "bez admina: kod 13" "$rc" "13"
has "bez admina: droga" "$out" "Ask the owner of this Mac to make your account an administrator (System Settings › Users & Groups), then paste the same line again."
sb_new stop-dysk; st free_gb 11; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(printf '\n' | eng run 2>&1); rc=$?
eq "mało miejsca: kod 12" "$rc" "12"
has "mało miejsca: diagnoza" "$out" "Only 11 GB free on this Mac. modularOS needs 20 GB."
has "mało miejsca: droga" "$out" "Free up space in Apple menu › System Settings › General › Storage, then paste the same line again."
eq "mało miejsca: zero zmian" "$(changes)" "0"
sb_new stop-siec; st offline; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(printf '\n\n' | eng run 2>&1); rc=$?
eq "bez github.com: kod 12" "$rc" "12"
has "bez github.com: prawdziwa diagnoza" "$out" "Cannot reach github.com (waited 5 seconds)."
hasnt "bez github.com: bez „No internet connection”" "$out" "No internet connection"
has "bez github.com: droga" "$out" "modularOS downloads its code from GitHub. Check Wi-Fi, VPN or your company network."
has "bez github.com: ponowienie w miejscu" "$out" "Press Enter to try again, or Ctrl-C to stop."
eq "bez github.com: dwa Entery = trzy próby połączenia" "$(grep -c '^READ curl https://github.com' "$SB/calls.log")" "3"
eq "bez github.com: bez osobnego pytania o kod publiczny" "$(grep -c 'info/refs' "$SB/calls.log")" "0"
eq "bez github.com: zero zmian" "$(changes)" "0"
out=$(yes '' 2>/dev/null | head -20 | eng run 2>&1); rc=$?
eq "bez github.com: limit ponowień, kod 12" "$rc" "12"
eq "bez github.com: najwyżej 5 pytań o ponowienie" "$(printf '%s' "$out" | grep -o 'Press Enter to try again' | wc -l | tr -d ' ')" "5"
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "bez github.com na sucho: kod 12 bez pytania" "$rc" "12"
hasnt "na sucho: bez pytania o ponowienie" "$out" "Press Enter to try again"

# ─────────────────────────────────────────────────────────
# Plan instalacji zależnie od agentów na Macu: sam Claude Code (jak dotąd), sam Codex, oba.
sb_codex() { mkdir -p "$SB/home/.local/bin"; cp "$ATR/narzedzie" "$SB/home/.local/bin/codex"; }
plan_ids() { grep '"ev":"cmd"' "$1" | sed -n 's/.*"id":"\([a-z-]*\)".*/\1/p' | sort -u | tr '\n' ' '; }

t_begin "Plan: sam Claude Code (bez Codexa) wygląda jak dotąd"
sb_new agent-claude; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun ag-claude-plan 0 plan --json --phase bootstrap
has "sam Claude: plan instaluje Claude Code" "$(plan_ids "$OUT")" "claude "
has "sam Claude: plan loguje do Claude" "$(plan_ids "$OUT")" "claude-login"
out=$(eng run --dry-run < /dev/null 2>&1)
has "sam Claude na sucho: instalator Claude Code w planie" "$out" "claude.ai/install.sh"
hasnt "sam Claude na sucho: bez zdania o Codexie" "$out" "Not part of this setup: Claude Code."
jrun ag-claude-zgody 0 consent list --json
has "sam Claude: t.claude domyślnie włączona" "$(grep '"id":"t.claude"' "$OUT")" '"default":true'

t_begin "Plan: sam Codex — bez kroków claude i claude-login, przebieg do końca, wznowienie"
sb_new agent-codex; sb_codex; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun ag-codex-plan 0 plan --json --phase bootstrap
P=$(plan_ids "$OUT")
hasnt "sam Codex: plan bez kroku claude" " $P" " claude "
hasnt "sam Codex: plan bez kroku claude-login" "$P" "claude-login"
has "sam Codex: plan nadal buduje aplikację" "$P" "app"
eq "sam Codex: claude = off" "$(step_state "$OUT" claude)" "off"
has "sam Codex: wiersz Claude Code" "$(grep '"id":"claude"' "$OUT")" "Not installed. Not needed: Codex is on this Mac."
has "sam Codex: wiersz logowania" "$(grep '"id":"claude-login"' "$OUT")" "Not needed without Claude Code."
sb_consent d.gmail d.calendar
jrun ag-codex-app 3 check --json --phase app
has "sam Codex: krok hooków nazwany neutralnie" "$(grep '"id":"hooks"' "$OUT")" '"title":"Agent hooks"'
has "sam Codex: hooki bez zależności od Claude" "$(grep '"id":"hooks"' "$OUT")" '"consent":[],"deps":["daemon"]'
has "sam Codex: Gmail mówi, czego potrzebuje" "$(grep '"id":"gmail"' "$OUT")" "Needs Claude. Gmail is read through your Claude account."
has "sam Codex: Kalendarz mówi, czego potrzebuje" "$(grep '"id":"calendar"' "$OUT")" "Needs Claude. Calendar is read through your Claude account."
jrun ag-codex-zgody 0 consent list --json
has "sam Codex: t.claude domyślnie wyłączona" "$(grep '"id":"t.claude"' "$OUT")" '"default":false'
has "sam Codex: treść zgody mówi, że opcjonalna" "$(grep '"id":"t.claude"' "$OUT")" "Optional here: Codex is already on this Mac."
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "sam Codex na sucho: kod 0" "$rc" "0"
hasnt "sam Codex na sucho: bez instalatora Claude Code" "$out" "claude.ai/install.sh"
hasnt "sam Codex na sucho: Claude nie na liście pominiętych" "$out" "(skipped:"
has "sam Codex na sucho: zdanie pod planem" "$out" "Not part of this setup: Claude Code. Glauka, notes and advisors need it. You can add it later in modularOS: menu bar › Set Up…"
has "zdanie wstępne bez wymuszonego Claude Code" "$out" "Claude Code is added only if no coding agent is on this Mac."
eq "sam Codex na sucho: zero zmian" "$(changes)" "0"
printf '\n' | eng run --phase bootstrap > "$SB/ag-codex.txt" 2>&1; rc=$?
eq "sam Codex: run kod 0" "$rc" "0"
A=$(cat "$SB/ag-codex.txt")
hasnt "sam Codex: wywołania bez instalatora Claude Code" "$(calls)" "claude.ai/install.sh"
hasnt "sam Codex: wywołania bez claude auth login" "$(calls)" "claude auth login"
has "sam Codex: aplikacja otwarta" "$(calls)" "CHANGE open $SB/root/Applications/moduleONE.app"
hasnt "sam Codex: koniec bez „turned them off”" "$A" "Skipped, because you turned them off"
has "sam Codex: koniec mówi, co wymaga Claude Code" "$A" "After that, Set Up offers more. Glauka and advisors need Claude Code; every step can be skipped."
jrun ag-codex-zgody2 0 consent list --json
has "sam Codex: t.claude niezapisana przez instalator" "$(grep '"id":"t.claude"' "$OUT")" '"source":""'
jrun ag-codex-po 0 check --json --phase bootstrap
eq "sam Codex: po run zostaje off tylko claude i claude-login" "$(grep -c '"state":"off"' "$OUT")" "2"
printf '\n' | eng run --phase bootstrap > "$SB/ag-codex2.txt" 2>&1; rc=$?
eq "sam Codex: wznowienie kod 0" "$rc" "0"
hasnt "sam Codex: wznowienie nadal bez Claude Code" "$(calls)" "claude.ai/install.sh"
eng consent set t.claude on >/dev/null 2>&1
jrun ag-codex-wlaczona 0 plan --json --phase bootstrap
has "sam Codex z włączoną t.claude: Claude Code wraca do planu" "$(plan_ids "$OUT")" "claude "

t_begin "Plan: Claude Code i Codex — logowanie do Claude opcjonalne"
sb_new agent-oba; sb_codex; sb_claude; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun ag-oba-plan 0 plan --json --phase bootstrap
P=$(plan_ids "$OUT")
hasnt "oba: plan bez kroku claude" " $P" " claude "
hasnt "oba: plan bez claude-login" "$P" "claude-login"
eq "oba: claude = ok" "$(step_state "$OUT" claude)" "ok"
has "oba: wiersz logowania mówi, co go potrzebuje" "$(grep '"id":"claude-login"' "$OUT")" "Not signed in. Glauka, notes and advisors need it: run claude and sign in."
out=$(eng run --dry-run < /dev/null 2>&1)
hasnt "oba na sucho: bez zdania o braku Claude Code" "$out" "Not part of this setup: Claude Code."
hasnt "oba na sucho: logowanie nie na liście pominiętych" "$out" "(skipped:"
hasnt "oba: wiersz logowania nie mówi „Not needed”" "$(grep '"id":"claude-login"' "$OUT")" "Not needed"

t_begin "Bez Claude Code i bez Codexa: Gmail i Kalendarz czekają na logowanie do Claude"
sb_new agent-zaden; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
sb_consent d.gmail d.calendar
jrun ag-zaden-app 3 check --json --phase app
eq "żaden agent: Gmail = blocked" "$(step_state "$OUT" gmail)" "blocked"
has "żaden agent: Gmail czeka na logowanie" "$(grep '"id":"gmail"' "$OUT")" '"detail":"Waits for Signed in to Claude."'
eq "żaden agent: Kalendarz = blocked" "$(step_state "$OUT" calendar)" "blocked"
has "żaden agent: Kalendarz czeka na logowanie" "$(grep '"id":"calendar"' "$OUT")" '"detail":"Waits for Signed in to Claude."'
hasnt "żaden agent: bez „Needs Claude”" "$(cat "$OUT")" "Needs Claude"
eng consent set t.claude off >/dev/null 2>&1
jrun ag-zaden-wyl 3 check --json --phase app
has "żaden agent, t.claude wyłączona: Gmail nadal czeka na logowanie" "$(grep '"id":"gmail"' "$OUT")" '"detail":"Waits for Signed in to Claude."'
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "żaden agent, t.claude wyłączona, na sucho: kod 0" "$rc" "0"
eq "żaden agent: lista pominiętych wyjaśnia Claude Code i logowanie" "$(printf '%s\n' "$out" | grep -A1 -E '^  (Claude Code|Signed in to Claude)$' | grep -c '(skipped: you turned this off)')" "2"
hasnt "żaden agent: bez zdania o Codexie" "$out" "Not part of this setup: Claude Code."

t_begin "Codex i za stary Claude Code: krok opcjonalny z prawdziwym stanem, bez wymuszania"
sb_new agent-stary; sb_codex; sb_claude; st claude_version 2.0.1; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun ag-stary-plan 0 plan --json --phase bootstrap
eq "stary Claude przy Codexie: stan outdated" "$(step_state "$OUT" claude)" "outdated"
has "stary Claude przy Codexie: prawdziwy stan i dopisek" "$(grep '"ev":"step","id":"claude"' "$OUT")" '"detail":"Version 2.0.1 is too old; 2.1.303 or newer is needed. Optional: Codex is on this Mac."'
hasnt "stary Claude przy Codexie: nie „Not needed”" "$(grep '"ev":"step","id":"claude"' "$OUT")" "Not needed"
P=$(plan_ids "$OUT")
hasnt "stary Claude przy Codexie: plan bez kroku claude" " $P" " claude "
has "stary Claude przy Codexie: logowanie mówi, co go potrzebuje" "$(grep '"id":"claude-login"' "$OUT")" "Not signed in. Glauka, notes and advisors need it: run claude and sign in."
hasnt "stary Claude przy Codexie: logowanie nie „Not needed”" "$(grep '"id":"claude-login"' "$OUT")" "Not needed"
jrun ag-stary-only 0 plan --json --phase bootstrap --only claude
has "stary Claude przy Codexie: --only claude pokazuje polecenie aktualizacji" "$(plan_ids "$OUT")" "claude"
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "stary Claude przy Codexie na sucho: kod 0" "$rc" "0"
has "stary Claude przy Codexie na sucho: wiersz z prawdziwym stanem" "$out" "Version 2.0.1 is too old; 2.1.303 or newer is needed. Optional: Codex is on this Mac."
has "stary Claude przy Codexie na sucho: zdanie o opcjonalnej aktualizacji" "$out" "Not part of this setup: updating Claude Code. Glauka, notes and advisors need it. You can do it later in modularOS: menu bar › Set Up…"
hasnt "stary Claude przy Codexie na sucho: nie na liście pominiętych" "$out" "(skipped:"
hasnt "stary Claude przy Codexie na sucho: bez zdania o braku Claude Code" "$out" "Not part of this setup: Claude Code."
printf '\n' | eng run --phase bootstrap > "$SB/ag-stary.txt" 2>&1; rc=$?
eq "stary Claude przy Codexie: run kod 0" "$rc" "0"
hasnt "stary Claude przy Codexie: run nie aktualizuje Claude Code" "$(calls)" "CHANGE claude update"
hasnt "stary Claude przy Codexie: run nie instaluje Claude Code" "$(calls)" "claude.ai/install.sh"
eq "stary Claude przy Codexie: wersja bez zmian" "$(cat "$SB/stan/claude_version")" "2.0.1"
jrun ag-stary-fix 11 fix claude --json
eq "stary Claude przy Codexie: fix bez zgody t.claude niczego nie zmienia" "$(cat "$SB/stan/claude_version")" "2.0.1"
eng consent set t.claude on >/dev/null 2>&1
jrun ag-stary-zgoda 0 plan --json --phase bootstrap
has "stary Claude, t.claude włączona: aktualizacja wraca do planu" " $(plan_ids "$OUT")" " claude "
hasnt "stary Claude, t.claude włączona: bez dopisku o Codexie" "$(grep '"ev":"step","id":"claude"' "$OUT")" "Optional: Codex is on this Mac."

t_begin "Bez Codexa za stary Claude Code jest w planie jak dotąd"
sb_new agent-stary-sam; sb_claude; st claude_version 2.0.1; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun ag-stary-sam 0 plan --json --phase bootstrap
has "sam stary Claude: aktualizacja w planie" " $(plan_ids "$OUT")" " claude "
hasnt "sam stary Claude: bez dopisku o Codexie" "$(grep '"ev":"step","id":"claude"' "$OUT")" "Optional"

t_begin "Kanał aktualizacji: channel zapisuje konfigurację i niczego nie pobiera"
sb_new kanal; XENV=(MO_REPO=demo/modularos)
SHT="$SB/home/.modular-context/setup/state.tsv"
out=$(eng channel 2>&1); rc=$?
eq "channel: kod 0" "$rc" "0"
has "channel: domyślnie repo instalatora i main" "$out" "Updates come from demo/modularos, branch main (the default)."
out=$(eng channel set demo/kandydat 2>&1); rc=$?
eq "channel set: kod 0" "$rc" "0"
has "channel set: mówi, skąd teraz" "$out" "Updates now come from demo/kandydat, branch main."
has "channel set: niczego nie pobiera" "$out" "Nothing was downloaded."
eq "channel set: zero wywołań atrap (bez sieci i gita)" "$(nlines)" "0"
has "channel set: update.repo w konfiguracji" "$(cat "$SHT")" "config:update.repo	demo/kandydat"
has "channel set: update.branch domyślnie main" "$(cat "$SHT")" "config:update.branch	main"
eng channel set demo/kandydat feat/rc >/dev/null 2>&1
has "channel set z gałęzią" "$(cat "$SHT")" "config:update.branch	feat/rc"
has "channel get po zmianie" "$(eng channel get 2>&1)" "Updates come from demo/kandydat, branch feat/rc."
eng channel set 'zle repo' >/dev/null 2>&1; eq "channel set: złe repo → 2" "$?" "2"
eng channel set demo/.. >/dev/null 2>&1; eq "channel set: repo .. → 2" "$?" "2"
eng channel set demo/x -zla >/dev/null 2>&1; eq "channel set: zła gałąź → 2" "$?" "2"
eng channel set demo/x 'a..b' >/dev/null 2>&1; eq "channel set: gałąź z .. → 2" "$?" "2"
eng channel bzdura >/dev/null 2>&1; eq "channel: nieznane podpolecenie → 2" "$?" "2"
has "channel: złe wartości nie nadpisały kanału" "$(cat "$SHT")" "config:update.repo	demo/kandydat"
out=$(eng channel set demo/inne --dry-run 2>&1)
has "channel set na sucho: nic nie zmienia" "$(cat "$SHT")" "config:update.repo	demo/kandydat"
has "channel set na sucho: mówi to" "$out" "Nothing was changed."
out=$(eng channel reset 2>&1); rc=$?
eq "channel reset: kod 0" "$rc" "0"
hasnt "channel reset: bez update.repo" "$(cat "$SHT")" "config:update.repo"
hasnt "channel reset: bez update.branch" "$(cat "$SHT")" "config:update.branch"
has "channel reset: domyślny kanał" "$out" "Updates come from demo/modularos, branch main (the default)."
eq "channel: nadal zero wywołań atrap" "$(nlines)" "0"
jrun kanal-json 2 channel --json

# ─────────────────────────────────────────────────────────
t_begin "SDK narzędzi Apple: Command Line Tools 27 bez Xcode (ta sama funkcja co scripts/zbuduj.sh)"
CLTD="Library/Developer/CommandLineTools"
sb_sdk() { # <domyślne SDK> [SDK 26.x] → atrapa xcrun i katalogi SDK w sztucznym korzeniu
  local v
  cp "$ATR/xcrun" "$SB/root/usr/bin/xcrun"; st sdk_default "$1"
  for v in "$@"; do mkdir -p "$SB/root/$CLTD/SDKs/MacOSX$v.sdk"; echo '{}' > "$SB/root/$CLTD/SDKs/MacOSX$v.sdk/SDKSettings.json"; done
}
SDK_DROGA="Install Xcode from the App Store, or Command Line Tools for Xcode 26 from developer.apple.com/download/all"
# run: zatrzymanie przed planem, nic nie zmienione
sb_new sdk-brak; sb_until app; sb_all_consents; sb_sdk 27.2; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
out=$(printf '\n' | eng run 2>&1); rc=$?
eq "CLT 27 bez SDK 26: run kończy kodem 10" "$rc" "10"
has "CLT 27 bez SDK 26: diagnoza" "$out" "Apple's developer tools on this Mac can't build modularOS: their macOS 27.2 SDK needs the full Xcode, and no macOS 26 SDK is installed."
has "CLT 27 bez SDK 26: droga wyjścia" "$out" "$SDK_DROGA, then paste the same line again."
has "CLT 27 bez SDK 26: nic nie zmienione" "$out" "Nothing was changed on this Mac."
hasnt "CLT 27 bez SDK 26: zatrzymanie przed planem" "$out" "This is what will run:"
eq "CLT 27 bez SDK 26: zero zmian" "$(changes)" "0"
# okno aplikacji (--json): wiersz clt broken z wykonawcą human, naprawa = czekanie na człowieka z podpowiedzią
XENV=(MO_REPO=demo/modularos)
jrun sdk-check 3 check --json --only clt
eq "check: clt broken" "$(step_state "$OUT" clt)" "broken"
has "check: zdanie w wierszu, wykonawca human" "$(cat "$OUT")" '"detail":"Installed, but their macOS 27.2 SDK can'"'"'t build modularOS without the full Xcode, and no macOS 26 SDK is on this Mac.","fixer":"human"'
jrun sdk-plan 0 plan --json --only clt
hasnt "plan: bez instalacji Command Line Tools" "$(cat "$OUT")" '"ev":"cmd"'
jrun sdk-fix 10 fix clt --json
has "fix clt: podpowiedź z drogą wyjścia" "$(cat "$OUT")" '"ev":"wait","id":"clt","for":"click","hint":"'"$SDK_DROGA"', then press Fix again."'
jrun sdk-app 12 fix app --json
eq "fix app przy złym SDK: zablokowany, zero zmian" "$(changes)" "0"
# SDK 26.x jest: krok ok, plan bez zatrzymania (budowa sama je wybierze)
sb_new sdk-26; sb_until app; sb_app; sb_all_consents; sb_sdk 27.2 26.4; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun sdk-26-check 0 check --json --only clt
eq "CLT 27 z SDK 26.4: clt ok" "$(step_state "$OUT" clt)" "ok"
out=$(eng run --dry-run < /dev/null 2>&1); rc=$?
eq "CLT 27 z SDK 26.4: run na sucho kod 0" "$rc" "0"
hasnt "CLT 27 z SDK 26.4: bez zatrzymania" "$out" "can't build modularOS"
# CLT 26: bez zmian
sb_new sdk-clt26; sb_clt; sb_sdk 26.5; XENV=(MO_REPO=demo/modularos)
jrun sdk-clt26 0 check --json --only clt
eq "CLT 26: clt ok" "$(step_state "$OUT" clt)" "ok"
# świeże narzędzia Apple z SDK 27 (pobrane w tym przebiegu): po kroku clt droga wyjścia zamiast „nie wyszło”
sb_new sdk-swieze; sb_all_consents; sb_sdk 27.2; rm -rf "$SB/root/$CLTD/usr"
XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun sdk-swieze 10 fix clt --json
has "po instalacji CLT 27: podpowiedź z drogą wyjścia" "$(cat "$OUT")" '"ev":"wait","id":"clt","for":"click","hint":"'"$SDK_DROGA"', then press Fix again."'
hasnt "po instalacji CLT 27: nie „check still says”" "$(cat "$OUT")" '"reason":"verify"'
# zbuduj.sh kończy kodem 4 (SDK) w kroku app → czekanie na człowieka z tą samą drogą wyjścia
sb_new sdk-zbuduj4; sb_until app; sb_all_consents; st zbuduj_sdk; XENV=(MO_SETUP_ASSUME_TTY=1 MO_REPO=demo/modularos)
jrun sdk-zbuduj4 10 fix app --json
has "zbuduj.sh kod 4: wait z drogą wyjścia" "$(cat "$OUT")" '"ev":"wait","id":"app","for":"click","hint":"'"$SDK_DROGA"', then try again."'
out=$(printf '\n' | eng run 2>&1); rc=$?
eq "zbuduj.sh kod 4 w run: kod 10" "$rc" "10"
has "zbuduj.sh kod 4 w run: droga wyjścia w Terminalu" "$out" "$SDK_DROGA, then try again."

# ─────────────────────────────────────────────────────────
t_begin "Gotowa aplikacja z obrazu .dmg (MO_SETUP_MODE=app)"
NIEPOTRZEBNE="Not needed: this copy of modularOS was downloaded ready to use."
step_detail() { grep "\"ev\":\"step\",\"id\":\"$2\"" "$1" | tail -1 | sed -n 's/^.*"detail":"\([^"]*\)".*/\1/p'; }
step_deps() { grep "\"ev\":\"step\",\"id\":\"$2\"" "$1" | tail -1 | sed -n 's/^.*"deps":\(\[[^]]*\]\).*/\1/p'; }
# czysty Mac z samym Claude Code (zalogowanym): bez narzędzi Apple, bez Homebrew, bez klonu
sb_new app-czysty; sb_claude; st claude_logged; sb_consent t.claude; XENV=(MO_SETUP_MODE=app)
jrun app-czysty 3 check --json
for id in clt brew brew-path packages gh-login repo app; do
  eq "app: $id = off" "$(step_state "$OUT" "$id")" "off"
  eq "app: $id mówi, że niepotrzebny" "$(step_detail "$OUT" "$id")" "$NIEPOTRZEBNE"
done
for id in claude claude-login mac; do eq "app: $id = ok" "$(step_state "$OUT" "$id")" "ok"; done
for id in obsidian vault plugin plugin-on claude-perms fda gmail calendar; do
  eq "app bez zgody na Obsidiana: $id = off" "$(step_state "$OUT" "$id")" "off"
done
eq "app: jedyny wiersz do zrobienia to usługa (robi ją aplikacja)" \
  "$(grep '"ev":"step"' "$OUT" | grep -v '"state":"ok"' | grep -v '"state":"off"' | sed -n 's/.*"id":"\([a-z-]*\)".*/\1/p' | sort | tr '\n' ' ')" "daemon hooks "
eq "app: zero wywołań zmieniających stan" "$(changes)" "0"
# katalog zgód: narzędzia, hasło i budowa niedostępne w oknie
eng consent catalog --json > "$SB/kat.ndjson" 2>/dev/null
for c in t.tools t.admin t.app; do
  has "app: zgoda $c niedostępna" "$(grep "\"id\":\"$c\"" "$SB/kat.ndjson")" '"available":false'
done
has "app: zgoda t.claude dostępna" "$(grep '"id":"t.claude"' "$SB/kat.ndjson")" '"available":true'
eng consent set t.tools on > "$SB/kat-set.out" 2>&1
eq "app: consent set t.tools odmawia (kod 2)" "$?" "2"
# zgoda na Obsidiana bez Homebrew i bez Pythona: uczciwe „not available in this build” z jedną instrukcją, nic nie wisi
sb_new app-obsidian; sb_claude; st claude_logged; sb_consent t.claude t.obsidian; XENV=(MO_SETUP_MODE=app)
jrun app-obsidian 3 check --json
eq "app bez Homebrew: obsidian = off" "$(step_state "$OUT" obsidian)" "off"
has "app bez Homebrew: instrukcja pobrania" "$(step_detail "$OUT" obsidian)" "Not available in this build without Homebrew. Download Obsidian from obsidian.md"
eq "app bez Pythona i Gita: vault = off" "$(step_state "$OUT" vault)" "off"
has "app bez Pythona i Gita: jedna instrukcja" "$(step_detail "$OUT" vault)" "Not available in this build without Python 3.10 or newer and Git."
eq "app bez Pythona i Gita: plugin = off" "$(step_state "$OUT" plugin)" "off"
eq "app bez Pythona i Gita: claude-perms = off" "$(step_state "$OUT" claude-perms)" "off"
# Obsidian zainstalowany ręcznie, Python i Git z Homebrew: wtyczka zależy tylko od vaulta (bez klonu)
sb_new app-vault; sb_claude; st claude_logged; sb_tool python3 git; mkdir -p "$SB/root/Applications/Obsidian.app"
sb_consent t.claude t.obsidian; XENV=(MO_SETUP_MODE=app)
jrun app-vault 3 check --json
eq "app z Obsidianem: obsidian = ok" "$(step_state "$OUT" obsidian)" "ok"
eq "app z Pythonem i Gitem: vault prawdziwy (missing)" "$(step_state "$OUT" vault)" "missing"
eq "app: wtyczka zależy tylko od vaulta" "$(step_deps "$OUT" plugin)" '["vault"]'
eq "app: wtyczka czeka na vault, nie na klon" "$(step_detail "$OUT" plugin)" "Waits for Your vault."
eq "app: repo nadal off mimo braku klonu" "$(step_state "$OUT" repo)" "off"
# bez trybu: wiersze budowy jak dotąd (repo czeka, wtyczka zależy od klonu)
sb_new app-bez-trybu; sb_claude; st claude_logged; sb_consent t.claude t.obsidian
jrun app-bez-trybu 3 check --json
hasnt "bez trybu: repo nie jest „niepotrzebne”" "$(step_detail "$OUT" repo)" "$NIEPOTRZEBNE"
eq "bez trybu: wtyczka zależy od vaulta i klonu" "$(step_deps "$OUT" plugin)" '["vault","repo"]'
# zła wartość i tryb w start.sh: odmowa przed czymkolwiek
sb_new app-zly; XENV=(MO_SETUP_MODE=source)
eng check --json > "$SB/zly.out" 2> "$SB/zly.err"; rc=$?
eq "MO_SETUP_MODE=source: kod 2" "$rc" "2"
has "MO_SETUP_MODE=source: zdanie" "$(cat "$SB/zly.err")" "MO_SETUP_MODE must be app or unset"
eq "MO_SETUP_MODE=source: pusty strumień" "$(wc -c < "$SB/zly.out" | tr -d ' ')" "0"
XENV=(MO_SETUP_MODE=app MO_SETUP_AS_START=1)
eng > "$SB/start.out" 2> "$SB/start.err" < /dev/null; rc=$?
eq "MO_SETUP_MODE=app w start.sh: kod 2" "$rc" "2"
eq "MO_SETUP_MODE=app w start.sh: zero wywołań" "$(changes)" "0"

# ─────────────────────────────────────────────────────────
t_begin "Zgody: włączenie spod agenta tylko w aplikacji, wyłączenie dla każdego"
# Silnik jako dziecko procesu o podanej roli. Sprawdzenie wołającego włączone jawnie (w piaskownicy jest
# domyślnie wyłączone), łańcuch przodków liczony do pid tego testu.
#   claude / codex   proces nazwany jak agent
#   app              prawdziwy plik wykonywalny w moduleONE.app/Contents/MacOS (kopia bash z podpisem ad hoc)
#   udawana-app      /bin/bash z argv[0] wskazującym plik aplikacji
#   claude-app       agent, pod nim aplikacja, pod nią silnik
#   app-claude       aplikacja, pod nią agent, pod nim silnik
APPX=""
zg_app() {
  APPX="$SB/A/moduleONE.app/Contents/MacOS/moduleONE"
  mkdir -p "${APPX%/*}" && cp /bin/bash "$APPX" && /usr/bin/codesign -f -s - "$APPX" >/dev/null 2>&1
}
zg_run() { # <rola> <plik wyjścia> args… → $RC
  local role=$1 out=$2; shift 2
  local cmd=(env -i HOME="$SB/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TERM=dumb
    MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW="$NOW" MO_SETUP_WAIT=0
    MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR"
    MO_SETUP_TEST_CALLER_CHECK=1 MO_SETUP_TEST_TOP_PID=$$ ${XENV[@]+"${XENV[@]}"} /bin/bash "${ENG_PATH:-$ENGINE}" "$@")
  local body='"$@"; exit $?'
  case $role in
    brak) "${cmd[@]}" ;;
    claude|codex) ( exec -a "$role" /bin/bash -c "$body" "$role" "${cmd[@]}" ) ;;
    app) "$APPX" -c "$body" app "${cmd[@]}" ;;
    udawana-app) ( exec -a claude /bin/bash -c '( exec -a "$0" /bin/bash -c "\"\$@\"; exit \$?" "$0" "$@" ); exit $?' "$APPX" "${cmd[@]}" ) ;;
    claude-app) ( exec -a claude /bin/bash -c '"$0" -c "\"\$@\"; exit \$?" app "$@"; exit $?' "$APPX" "${cmd[@]}" ) ;;
    app-claude) "$APPX" -c '( exec -a claude /bin/bash -c "\"\$@\"; exit \$?" claude "$@" ); exit $?' app "${cmd[@]}" ;;
  esac > "$out" 2> "$out.err" < /dev/null
  RC=$?
}
zg_stan() { cat "$SB/home/.modular-context/setup/consents.tsv" 2>/dev/null; }
sb_new zgody-agent
check "atrapa aplikacji: kopia bash z podpisem ad hoc" zg_app
before=$(zg_stan)
XENV=(CLAUDECODE=1)
zg_run brak "$SB/b1.ndjson" consent set d.gmail on --json
eq "CLAUDECODE=1: kod 2" "$RC" "2"
check "CLAUDECODE=1: wyjście = zlote/B1 (cmp)" cmp -s "$SB/b1.ndjson" "$ZLOTE/B1-zgoda-spod-agenta.ndjson"
check "CLAUDECODE=1: stderr = zlote/B1 (cmp)" cmp -s "$SB/b1.ndjson.err" "$ZLOTE/B1-zgoda-spod-agenta.err"
eq "CLAUDECODE=1: stan zgód bez zmian" "$(zg_stan)" "$before"
XENV=(CLAUDE_CODE_ENTRYPOINT=cli)
zg_run brak "$SB/b2.out" consent set d.gmail on
eq "CLAUDE_CODE_ENTRYPOINT: kod 2" "$RC" "2"
eq "CLAUDE_CODE_ENTRYPOINT: jedno zdanie" "$(cat "$SB/b2.out.err")" "modularos-setup: Turning a data source on is done in the modularOS app."
XENV=()
for r in claude codex udawana-app app-claude; do
  zg_run "$r" "$SB/b-$r.out" consent set d.gmail on
  eq "przodek $r: kod 2" "$RC" "2"
  has "przodek $r: zdanie" "$(cat "$SB/b-$r.out.err")" "Turning a data source on is done in the modularOS app."
done
zg_run claude "$SB/b-t.out" consent set t.claude on
eq "przodek claude, zgoda narzędzia: kod 2" "$RC" "2"
has "przodek claude, zgoda narzędzia: zdanie" "$(cat "$SB/b-t.out.err")" "Turning this on is done in the modularOS app."
mkdir -p "$SB/home/Dokumenty"
zg_run claude "$SB/b-f.out" consent set d.files on --path "$SB/home/Dokumenty"
eq "przodek claude, foldery: kod 2" "$RC" "2"
eq "spod agenta: stan zgód bez zmian" "$(zg_stan)" "$before"
eq "spod agenta: zero wywołań atrap" "$(changes)" "0"
# aplikacja jako bezpośredni rodzic: przechodzi jak dziś, także gdy wyżej siedzi agent i zmienna
zg_run app "$SB/a1.out" consent set d.gmail on --source app
eq "rodzic = aplikacja: kod 0" "$RC" "0"
has "rodzic = aplikacja: zapisane" "$(zg_stan)" "d.gmail	on	$NOW	app"
XENV=(CLAUDECODE=1)
zg_run claude-app "$SB/a2.out" consent set d.calendar on --source app
eq "agent nad aplikacją, CLAUDECODE=1: kod 0" "$RC" "0"
has "agent nad aplikacją: zapisane" "$(zg_stan)" "d.calendar	on	$NOW	app"
# wyłączenie zmniejsza dostęp: wolno każdemu
zg_run claude "$SB/o1.out" consent set d.gmail off
eq "off spod agenta (zmienna i przodek): kod 0" "$RC" "0"
has "off spod agenta: zapisane" "$(zg_stan)" "d.gmail	off	$NOW	app"
XENV=()
zg_run brak "$SB/o2.out" consent set d.calendar off
eq "off bez agenta: kod 0" "$RC" "0"
# bez sygnału agenta (np. Terminal człowieka): przechodzi jak dziś
zg_run brak "$SB/n1.out" consent set d.gmail on
eq "bez agenta: kod 0" "$RC" "0"
has "bez agenta: zapisane" "$(zg_stan)" "d.gmail	on	$NOW	app"
# test pada po zdjęciu warunku: silnik bez sprawdzenia wołającego zapisuje zgodę spod agenta
sed 's/^      if \[ "\$val" = on \] && ! mo_caller_may_turn_on; then$/      if false; then/' "$ENGINE" > "$SB/bez-warunku"
check "silnik bez warunku przygotowany" grep -q '^      if false; then$' "$SB/bez-warunku"
sb_new zgody-agent-mutant; zg_app >/dev/null 2>&1
ENG_PATH="$T_BASE/zgody-agent/bez-warunku"
XENV=(CLAUDECODE=1)
zg_run claude "$SB/m.out" consent set d.gmail on
eq "bez warunku: zgoda spod agenta przechodzi (więc testy wyżej by padły)" "$RC" "0"
has "bez warunku: zgoda zapisana" "$(zg_stan)" "d.gmail	on"
unset ENG_PATH; XENV=()

# ─────────────────────────────────────────────────────────
t_begin "Zgody: wyjątek piaskownicy działa tylko w piaskownicy"
# Zmienne testowe (MO_SETUP_TEST_CALLER_CHECK pusta, MO_SETUP_TEST_TOP_PID) wyłączają strażnika tylko wtedy, gdy
# folder stanu leży w /private/tmp. Folder stanu poza nim: katalog tymczasowy konta w /var/folders.
#   claude-posrednik   agent, pod nim pośrednik (bash), pod nim silnik; MO_SETUP_TEST_TOP_PID = pid pośrednika
POZA_DIR=$(/usr/bin/mktemp -d "$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)mo-zgody-poza.XXXXXX")
POZA_REAL=$(cd "$POZA_DIR" && pwd -P)
case $POZA_REAL in /private/tmp/*|/tmp/*) POZA_OK=0 ;; /?*) POZA_OK=1 ;; *) POZA_OK=0 ;; esac
eq "folder stanu poza piaskownicą leży poza /private/tmp" "$POZA_OK" "1"
zg_posrednik() { # <plik wyjścia> <folder stanu> args… → $RC
  local out=$1 home=$2; shift 2
  printf '%s\n' '#!/bin/bash' \
    'a=(); for x in "$@"; do [ "$x" = MO_SETUP_TEST_TOP_PID=@TOP@ ] && x=MO_SETUP_TEST_TOP_PID=$$; a+=("$x"); done' \
    '"${a[@]}"; exit $?' > "$SB/posrednik.sh"
  local cmd=(env -i HOME="$SB/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TERM=dumb
    MO_SETUP_ROOT="$SB/root" MO_SETUP_SANDBOX_ONLY=1 MO_SETUP_NOW="$NOW" MO_SETUP_WAIT=0
    MO_STUB_STATE="$SB/stan" MO_STUB_LOG="$SB/calls.log" MO_STUB_DIR="$STUBDIR"
    MO_SETUP_HOME="$home" MO_SETUP_TEST_CALLER_CHECK=1 MO_SETUP_TEST_TOP_PID=@TOP@ /bin/bash "${ENG_PATH:-$ENGINE}" "$@")
  ( exec -a claude /bin/bash -c '/bin/bash "$0" "$@"; exit $?' "$SB/posrednik.sh" "${cmd[@]}" ) > "$out" 2> "$out.err" < /dev/null
  RC=$?
}
zg_poza() { cat "$POZA_DIR/$1/consents.tsv" 2>/dev/null; }
sb_new zgody-poza
# 1. Pusta MO_SETUP_TEST_CALLER_CHECK poza piaskownicą nie wyłącza sprawdzenia.
XENV=(CLAUDECODE=1 MO_SETUP_TEST_CALLER_CHECK= MO_SETUP_HOME="$POZA_DIR/s1")
zg_run brak "$SB/p1.out" consent set d.gmail on
eq "poza piaskownicą, bez MO_SETUP_TEST_CALLER_CHECK: kod 2" "$RC" "2"
eq "poza piaskownicą, bez MO_SETUP_TEST_CALLER_CHECK: stan zgód bez zmian" "$(zg_poza s1)" ""
XENV=()
# 2. MO_SETUP_TEST_TOP_PID poza piaskownicą jest pomijany: agent nad pośrednikiem nadal się liczy.
zg_posrednik "$SB/p2.out" "$POZA_DIR/s2" consent set d.gmail on
eq "poza piaskownicą, MO_SETUP_TEST_TOP_PID pod agentem: kod 2" "$RC" "2"
eq "poza piaskownicą, MO_SETUP_TEST_TOP_PID pod agentem: stan zgód bez zmian" "$(zg_poza s2)" ""
# Ten sam układ w piaskownicy: MO_SETUP_TEST_TOP_PID ucina łańcuch na pośredniku, więc zgoda przechodzi.
zg_posrednik "$SB/p3.out" "$SB/home/.modular-context/setup" consent set d.gmail on
eq "w piaskownicy, MO_SETUP_TEST_TOP_PID pod agentem: kod 0" "$RC" "0"
has "w piaskownicy, MO_SETUP_TEST_TOP_PID pod agentem: zapisane" "$(zg_stan)" "d.gmail	on	$NOW	app"
eq "poza piaskownicą: zero wywołań atrap" "$(changes)" "0"
# test pada po popsuciu wyjątku: silnik, w którym wyjątek piaskownicy obowiązuje wszędzie, przepuszcza oba przypadki
sed 's/^  \[ "\${MO_SETUP_SANDBOX_ONLY:-}" = 1 \] || return 1$/  return 0/' "$ENGINE" > "$SB/zawsze-piaskownica"
eq "silnik z wyjątkiem wszędzie przygotowany (zmieniona jedna linia)" \
  "$(diff "$ENGINE" "$SB/zawsze-piaskownica" | grep -c '^[<>]')" "2"
ENG_PATH="$T_BASE/zgody-poza/zawsze-piaskownica"
XENV=(CLAUDECODE=1 MO_SETUP_TEST_CALLER_CHECK= MO_SETUP_HOME="$POZA_DIR/m1")
zg_run brak "$SB/pm1.out" consent set d.gmail on
eq "wyjątek wszędzie: pusta MO_SETUP_TEST_CALLER_CHECK przepuszcza (więc test 1 by padł)" "$RC" "0"
XENV=()
zg_posrednik "$SB/pm2.out" "$POZA_DIR/m2" consent set d.gmail on
eq "wyjątek wszędzie: MO_SETUP_TEST_TOP_PID przepuszcza (więc test 2 by padł)" "$RC" "0"
unset ENG_PATH
rm -rf -- "${POZA_DIR:?}"

rm -rf -- "${T_BASE:?}"
t_summary
