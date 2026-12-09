/** Folder przewodnika (guide-bash-guard.ts): obcy Bash w sesji przewodnika dostaje odmowę prosto z prośby o zgodę
 *  (HookIntake.decide), a pojedyncze polecenie `modularos` i pomocnik notatek idą zwykłą drogą do człowieka, bez
 *  odmowy i bez zatwierdzenia przez strażnika. Folder i dom tylko w katalogu tymczasowym. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ControlBridge } from "./control-bridge";
import { HookIntake } from "./hook-intake";
import { GUIDE_DENY_MESSAGE, guideBashVerdict, guideCommandAllowed } from "./guide-bash-guard";
import { SessionStore } from "../session-store";

const SID = "abcdef12-3456-4890-abcd-ef1234567890";
const NO_TERM = { mcTerminalId: null, termSessionId: null, termProgram: null };

async function home() {
  const h = await mkdtemp(join(tmpdir(), "mc-guide-home-"));
  await mkdir(join(h, "modularOS-guide", "sub"), { recursive: true });
  await mkdir(join(h, "work"), { recursive: true });
  // Pomocnik notatek w folderze przewodnika (zwykły plik, jak po instalacji skilla notatek).
  await mkdir(join(h, "modularOS-guide", ".claude/skills/modularos-notes/scripts"), { recursive: true });
  await writeFile(join(h, "modularOS-guide", NOTES), "#!/bin/bash\n", { mode: 0o700 });
  return h;
}

const NOTES = ".claude/skills/modularos-notes/scripts/notes";
/** Proste z wyglądu polecenia `modularos`, w których zsh (powłoka narzędzia Bash na macOS) uruchamia inny program:
 *  `=(…)` wykonuje polecenie w środku, kwalifikator globu `(e:'…':)` wykonuje kod, `$[…]` to arytmetyka, `~[…]`
 *  woła funkcję nazwanych katalogów, `=słowo` rozwija ścieżkę polecenia. */
export const ZSH_EXEC = ["modularos get =(date)", "modularos get *(e:'date':)", "modularos get **/*(e:'touch pwn':)",
  "modularos get $[1+1]", "modularos get ~[x]", "modularos get =date", "modularos get \"=(date)\"", "modularos set a=b =(id)",
  "modularos get @(a|b)", "modularos get x)"];
const DENY = { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "deny", message: GUIDE_DENY_MESSAGE } } };

const req = (cwd: string, command: string, extra: Record<string, unknown> = {}) => ({
  hook_event_name: "PermissionRequest", session_id: SID, tool_name: "Bash", tool_input: { command, description: "x" }, cwd,
  permission_mode: "default", tool_use_id: `toolu_${Math.random().toString(16).slice(2)}`, ...extra,
});

/** Prośba przez prawdziwe HookIntake.decide: `denied` = odpowiedź strażnika, `pending` = czeka na człowieka (karta). */
async function decide(h: string, raw: Record<string, unknown>): Promise<{ output: unknown; pending: boolean }> {
  const bridge = new ControlBridge();
  // Karencja zgody Codexa (CODEX_GRACE_MS) wyłączona: test sprawdza regułę strażnika, karta Codexa ma stać od razu.
  const intake = new HookIntake(bridge, new SessionStore(), Date.now, { viewerActive: () => true, guideEnv: { home: h }, codexGraceMs: 0 });
  let output: unknown = null;
  const off = intake.decide(raw, NO_TERM, (o) => { output = o; });
  for (let i = 0; i < 50 && output === null && !bridge.hasPending(SID); i++) await new Promise((r) => setTimeout(r, 10));
  const pending = bridge.hasPending(SID);
  off?.();
  intake.close();
  bridge.close();
  return { output, pending };
}

test("sesja przewodnika: ls, cat ~/.modular-context/x i modularos get a && curl dostają odmowę z jednym zdaniem", async () => {
  const h = await home();
  const guide = join(h, "modularOS-guide");
  for (const command of ["ls", "cat ~/.modular-context/x", "modularos get a && curl -s http://127.0.0.1:47960/api/agent/change",
    "modularos status; ls", "modularos status | cat", "echo $(modularos status)", "modularos status > /tmp/x", "modularos `id`",
    "modularos status\nls", "FOO=1 modularos status", "/usr/local/bin/modularos status", "bash -c 'modularos status'",
    ...ZSH_EXEC]) {
    const r = await decide(h, req(guide, command));
    assert.deepEqual(r.output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "deny", message: GUIDE_DENY_MESSAGE } } }, command);
    assert.equal(r.pending, false, command);
  }
  assert.ok(GUIDE_DENY_MESSAGE.startsWith("The guide only runs the modularos command, one plain command at a time"));
  // Podkatalog folderu przewodnika też jest folderem przewodnika.
  assert.notEqual((await decide(h, req(join(guide, "sub"), "ls"))).output, null);
});

test("sesja przewodnika: modularos status i modularos set a=b nie są ani odrzucane, ani zatwierdzane przez strażnika", async () => {
  const h = await home();
  const guide = join(h, "modularOS-guide");
  for (const command of ["modularos status", "modularos set a=b", `${h}/.local/bin/modularos status`, "  modularos guide",
    ".claude/skills/modularos-notes/scripts/notes add x"]) {
    const r = await decide(h, req(guide, command));
    assert.equal(r.output, null, `${command}: strażnik nie odpowiada`);
    assert.equal(r.pending, true, `${command}: zwykła karta zgody`);
  }
});

test("poza folderem przewodnika strażnik nie ma zdania; inne narzędzia też nie; dom za dowiązaniem liczy się po rozwinięciu", async () => {
  const h = await home();
  const r = await decide(h, req(join(h, "work"), "ls"));
  assert.deepEqual([r.output, r.pending], [null, true]);
  assert.equal(await guideBashVerdict(req(join(h, "work"), "ls", { mc_agent: "codex" }), { home: h }), null);
  assert.equal(await guideBashVerdict({ ...req(join(h, "modularOS-guide"), "ls"), tool_name: "Read", tool_input: { file_path: "/x" } }, { home: h }), null);
  // Dom za dowiązaniem: folder przewodnika liczony po rozwinięciu, tak jak `cwd` od Claude Code.
  const linked = `${h}-link`;
  await symlink(h, linked);
  assert.equal(await guideBashVerdict(req(join(h, "modularOS-guide"), "ls"), { home: linked }), "deny");
  assert.equal(await guideBashVerdict(req(join(h, "modularOS-guide-old"), "ls"), { home: h }), null, "inny folder o podobnej nazwie");
  // Folder o tej samej nazwie w innym miejscu (założony i nieistniejący): zwykła karta zgody, bez odmowy.
  await mkdir(join(h, "proj", "modularOS-guide"), { recursive: true });
  for (const cwd of [join(h, "proj", "modularOS-guide"), join(h, "gone", "modularOS-guide")]) {
    const o = await decide(h, req(cwd, "ls"));
    assert.deepEqual([o.output, o.pending], [null, true], cwd);
  }
});

test("pojedyncze proste polecenie: nazwa albo pełna ścieżka w domu, bez łączenia, przekierowań i podstawień", () => {
  const H = "/Users/x", G = "/Users/x/modularOS-guide";
  for (const ok of ["modularos", "modularos status", "modularos set notch.sound=off", "/Users/x/.local/bin/modularos get a", "~/.local/bin/modularos log",
    ".claude/skills/modularos-notes/scripts/notes list", `${G}/.claude/skills/modularos-notes/scripts/notes list`]) assert.equal(guideCommandAllowed(ok, H, G, true), true, ok);
  for (const no of ["", "ls", "modularos status && ls", "modularos status & ls", "modularos status || ls", "modularos a;b", "modularos <x", "modularos >x",
    "modularos $(x)", "modularos ${x}", "modularos `x`", "modularos a\nb", "modularos a\rb", "/Users/y/.local/bin/modularos status", "modularos-x status",
    "notes list"]) assert.equal(guideCommandAllowed(no, H, G, true), false, no);
});

test("pomocnik notatek tylko w samym folderze przewodnika, względnie albo po pełnej ścieżce; w podkatalogu odmowa", async () => {
  const h = await home();
  const guide = join(h, "modularOS-guide");
  const sub = join(guide, "sub");
  for (const command of [`${NOTES} add x`, `./${NOTES} list`, `${guide}/${NOTES} list`]) {
    const atRoot = await decide(h, req(guide, command));
    assert.deepEqual([atRoot.output, atRoot.pending], [null, true], `${command}: folder przewodnika`);
    const inSub = await decide(h, req(sub, command));
    assert.deepEqual(inSub.output, DENY, `${command}: podkatalog`);
  }
  const G = "/Users/x/modularOS-guide";
  for (const c of [`${NOTES} list`, `${G}/${NOTES} list`]) {
    assert.equal(guideCommandAllowed(c, "/Users/x", G, false), false, c);
    assert.equal(guideCommandAllowed(c, "/Users/x", G, true), true, c);
  }
});

test("pomocnik notatek po rozwinięciu dowiązań: dowiązanie, brak pliku albo cudzy pomocnik = odmowa", async () => {
  const h = await home();
  const guide = join(h, "modularOS-guide");
  // Pomocnik w innym folderze o tej samej budowie ścieżki: nie jest pomocnikiem przewodnika.
  await mkdir(join(h, "work", ".claude/skills/modularos-notes/scripts"), { recursive: true });
  await writeFile(join(h, "work", NOTES), "#!/bin/bash\n", { mode: 0o700 });
  assert.equal(await guideBashVerdict(req(guide, `${h}/work/${NOTES} list`), { home: h }), "deny", "cudzy pomocnik");
  assert.equal(await guideBashVerdict(req(guide, `${guide}/sub/../${NOTES} list`), { home: h }), "deny", "ścieżka z ..");
  // Plik pomocnika podmieniony na dowiązanie (nawet do pliku o tej samej treści): odmowa w każdej postaci.
  await rm(join(guide, NOTES));
  assert.equal(await guideBashVerdict(req(guide, `${NOTES} list`), { home: h }), "deny", "brak pliku");
  await symlink(join(h, "work", NOTES), join(guide, NOTES));
  for (const c of [`${NOTES} list`, `./${NOTES} list`, `${guide}/${NOTES} list`]) {
    assert.equal(await guideBashVerdict(req(guide, c), { home: h }), "deny", `dowiązanie: ${c}`);
  }
  // Katalog skilla notatek jako dowiązanie: też odmowa.
  const h2 = await home();
  const g2 = join(h2, "modularOS-guide");
  await rm(join(g2, ".claude/skills/modularos-notes"), { recursive: true });
  await symlink(join(h, "work", ".claude/skills/modularos-notes"), join(g2, ".claude/skills/modularos-notes"));
  assert.equal(await guideBashVerdict(req(g2, `${NOTES} list`), { home: h2 }), "deny", "katalog za dowiązaniem");
  // Katalog domowy w katalogu tymczasowym za dowiązaniem systemowym: sesja i pomocnik liczone po rozwinięciu.
  const h3 = await home();
  assert.equal(await guideBashVerdict(req(join(h3, "modularOS-guide"), `${NOTES} list`), { home: h3 }), null);
  // Prawdziwy pomocnik w folderze przewodnika: strażnik nie ma zdania (zwykła karta).
  assert.equal(await guideBashVerdict(req(join(h3, "modularOS-guide"), `${join(h3, "modularOS-guide")}/${NOTES} list`), { home: h3 }), null);
});

test("prośby Codexa w folderze przewodnika: ta sama reguła co dla Claude Code", async () => {
  const h = await home();
  const guide = join(h, "modularOS-guide");
  const codex = { mc_agent: "codex" };
  for (const command of ["ls", "modularos status && ls", "/usr/local/bin/modularos status"]) {
    const r = await decide(h, req(guide, command, codex));
    assert.deepEqual(r.output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "deny", message: GUIDE_DENY_MESSAGE } } }, command);
    assert.equal(r.pending, false, command);
  }
  for (const command of ["modularos status", ".claude/skills/modularos-notes/scripts/notes add x"]) {
    const r = await decide(h, req(guide, command, codex));
    assert.deepEqual([r.output, r.pending], [null, true], `${command}: zwykła karta zgody`);
  }
  assert.equal(await guideBashVerdict(req(join(guide, "sub"), ".claude/skills/modularos-notes/scripts/notes add x", codex), { home: h }), "deny");
});

test("zapis notatki heredoc z cytowanym znacznikiem przechodzi tylko dla pomocnika notatek w folderze przewodnika", async () => {
  const h = await home();
  const guide = join(h, "modularOS-guide");
  const body = "type: topic\nslug: harbor-api\ntitle: Harbor API\nstate: The owner's main backend: tests first; no $(pushes) | `ever` > main & {x}.\n";
  const note = (head: string, tail = "NOTE\n") => `${head}\n${body}${tail}`;
  const ok = [note(`${NOTES} write <<'NOTE'`), note(`${NOTES} write --replace <<'NOTE'`), note(`./${NOTES} write <<'NOTE'`),
    note(`${guide}/${NOTES} write <<'NOTE'`), note(`${NOTES} write << 'NOTE'`), note(`${NOTES} write <<"NOTE"`), note(`${NOTES} write <<'NOTE'`, "NOTE"),
    note(`  ${NOTES} write <<'EOF_1'`, "EOF_1\n\n")];
  for (const command of ok) {
    const r = await decide(h, req(guide, command));
    assert.deepEqual([r.output, r.pending], [null, true], `${command}: zwykła karta zgody`);
    assert.equal(guideCommandAllowed(command, h, guide, true), true, command);
    assert.equal(guideCommandAllowed(command, h, guide, false), false, `${command}: poza samym folderem przewodnika`);
  }
  const no = [
    note(`${NOTES} write <<NOTE`), // znacznik bez cudzysłowu: treść byłaby rozwijana
    note(`${NOTES} write <<-'NOTE'`),
    note(`${NOTES} write <<'NOTE' | cat`), // potok
    note(`${NOTES} write <<'NOTE' > /tmp/x`), // inne przekierowanie
    note(`${NOTES} write <<'NOTE' 2>&1`),
    note(`${NOTES} write <<'NOTE'; ls`), // drugie polecenie
    note(`${NOTES} write <<'NOTE' && ls`),
    note(`${NOTES} write $(id) <<'NOTE'`), // podstawienie w linii polecenia
    note(`${NOTES} write \`id\` <<'NOTE'`),
    note(`${NOTES} write --replace --x <<'NOTE'`),
    note(`${NOTES} lint <<'NOTE'`), // tylko write
    note(`FOO=1 ${NOTES} write <<'NOTE'`),
    note(`${NOTES} write <<'NOTE'`, "NOTE\nls\n"), // polecenie po końcu heredoc
    `${NOTES} write <<'NOTE'\ntype: topic\nNOTE\nrm -rf x\nNOTE\n`, // znacznik w środku: reszta byłaby poleceniem
    `${NOTES} write <<'NOTE'\n${body}`, // brak końca
    note(`${NOTES} write <<'NOTE'`, "NOTE \n"),
    note(`${NOTES} write <<'NOTE'\r`),
    note(`modularos set a=b <<'NOTE'`), // heredoc nie dla polecenia modularos
    note(`modularos write <<'NOTE'`),
    note(`/usr/bin/notes write <<'NOTE'`),
    note(`${h}/work/${NOTES} write <<'NOTE'`), // cudzy pomocnik
    note(`bash -c '${NOTES} write' <<'NOTE'`),
  ];
  await mkdir(join(h, "work", ".claude/skills/modularos-notes/scripts"), { recursive: true });
  await writeFile(join(h, "work", NOTES), "#!/bin/bash\n", { mode: 0o700 });
  for (const command of no) {
    const r = await decide(h, req(guide, command));
    assert.deepEqual(r.output, DENY, command);
    assert.equal(r.pending, false, command);
  }
  // Folder przewodnika o ścieżce ze znakami powłoki: pełna ścieżka pomocnika w heredoc nie przechodzi (jak w prostym).
  for (const odd of ["/Users/a$(id)", "/Users/a`id`", "/Users/a;b"]) {
    const g = `${odd}/modularOS-guide`;
    assert.equal(guideCommandAllowed(note(`${g}/${NOTES} write <<'NOTE'`), odd, g, true), false, odd);
  }
  // W podkatalogu folderu przewodnika heredoc też dostaje odmowę.
  assert.deepEqual((await decide(h, req(join(guide, "sub"), ok[0]!))).output, DENY);
  // Pomocnik podmieniony na dowiązanie: odmowa także w postaci heredoc.
  await rm(join(guide, NOTES));
  await symlink(join(h, "work", NOTES), join(guide, NOTES));
  assert.equal(await guideBashVerdict(req(guide, ok[0]!), { home: h }), "deny");
});

/** Zgłoszenie bez karty: poprawne w jednej linii przechodzi, a każdy znak, który powłoka rozwija albo interpretuje,
 *  i każda sztuczka z rozkładem wiersza to osobny przypadek odmowy. */
const REPORT = "modularos report --kind problem";
const REPORT_OK = [`${REPORT} "The sound did not turn off after two tries."`,
  `${REPORT} "Zmiana dźwięku nie zadziałała: 2 próby, 100% porażek, a + c / d, x_y, user@host."`,
  `modularos report --kind setup-note "Setup went fine, Tailscale step was unclear."`, `modularos report --kind idea "Ünïcödé 東京 ok"`,
  `  ${REPORT}   "two  spaces inside"  `, `~/.local/bin/${REPORT} "full path, same rule"`];
const REPORT_NO: [string, string][] = [
  ["$VAR w tekście", `${REPORT} "a $HOME b"`], ["$VAR na końcu", `${REPORT} "a $MY_SECRET_ENV"`], ["$ samo", `${REPORT} "cost 5$"`],
  ["${VAR}", `${REPORT} "a \${HOME}"`], ["$(cmd)", `${REPORT} "a $(id)"`], ["$'…'", `${REPORT} $'a\\x41'`], ["$\"…\"", `${REPORT} $"a"`],
  ["$[…]", `${REPORT} "a $[1+1]"`], ["backtick", `${REPORT} "a \`id\`"`], ["ukośnik wstecz", `${REPORT} "a \\ b"`],
  ["gwiazdka w cudzysłowie", `${REPORT} "a * b"`], ["gwiazdka bez cudzysłowu", `${REPORT} *`], ["znak zapytania", `${REPORT} "why?"`],
  ["nawiasy kwadratowe", `${REPORT} "a [x] b"`], ["klamry", `${REPORT} "a {x,y} b"`], ["tylda w cudzysłowie", `${REPORT} "a ~ b"`],
  ["tylda bez cudzysłowu", `${REPORT} ~/.ssh/id_rsa`], ["wykrzyknik", `${REPORT} "a !! b"`], ["krzyżyk", `${REPORT} "a #1"`], ["znak równości", `${REPORT} "a = b"`],
  ["cudzysłów w środku", `${REPORT} "a \\"b\\" c"`], ["apostrof", `${REPORT} "it's broken"`], ["tekst w apostrofach", `${REPORT} 'a b'`],
  ["nowa linia", `${REPORT} "a\nb"`], ["tabulator w tekście", `${REPORT} "a\tb"`], ["tabulator między słowami", `modularos report\t--kind problem "a"`],
  ["znak sterujący", `${REPORT} "a\u0007b"`], ["escape", `${REPORT} "a\u001b[0m"`], ["NBSP poza cudzysłowem", `${REPORT} "a" $HOME`],
  ["separator wiersza", `${REPORT} "a b"`], ["sklejenie z $VAR", `${REPORT} "a"$HOME`], ["sklejenie ze słowem", `${REPORT} "a"b`],
  ["sklejenie z przodu", `${REPORT} b"a"`], ["tekst bez cudzysłowu", `${REPORT} broken`], ["$VAR bez cudzysłowu", `${REPORT} $HOME`],
  ["dwa argumenty tekstu", `${REPORT} "a" "b"`], ["argument po tekście", `${REPORT} "a" b`], ["pusty tekst", `${REPORT} ""`],
  ["bez --kind", `modularos report "a"`], ["rodzaj spoza listy", `modularos report --kind bug "a"`], ["--kind=", `modularos report --kind=problem "a"`],
  ["rodzaj w cudzysłowie", `modularos report --kind "problem" "a"`], ["rodzaj z $VAR", `modularos report --kind $K "a"`],
  ["bez tekstu (stdin)", REPORT], ["przekierowanie", `${REPORT} "a" > /tmp/x`], ["stdin z pliku", `${REPORT} < ~/.ssh/id_rsa`],
  ["łączenie", `${REPORT} "a" && ls`], ["średnik", `${REPORT} "a"; ls`], ["potok", `${REPORT} "a" | cat`],
  ["podpolecenie w cudzysłowie", `modularos "report" --kind problem "a"`], ["podpolecenie sklejone", `modularos report"" --kind problem "a"`],
  ["zmienna przed poleceniem", `X=1 ${REPORT} "a"`], ["env", `env ${REPORT} "a $HOME"`], ["command", `command ${REPORT} "a"`],
  ["exec", `exec ${REPORT} "a"`], ["sh -c", `sh -c '${REPORT} "a"'`], ["inna ścieżka", `/usr/local/bin/${REPORT} "a"`],
  ["pełna ścieżka z $VAR", `~/.local/bin/${REPORT} "a $HOME"`],
];
/** Inne podpolecenia bez karty (`mark`, `get`, `list`, `log`, `guide`, `status` i nieznane): tylko proste argumenty. */
const PLAIN_OK = ["modularos mark report-sent", "modularos get agents.hooks", "modularos get session.place", "modularos list this-mac",
  "modularos log", "modularos guide", "modularos status", "modularos", "~/.local/bin/modularos mark setup-done"];
const PLAIN_NO = ["modularos mark $HOME", "modularos mark \"$HOME\"", "modularos mark report-sent$X", "modularos mark *",
  "modularos mark ~", "modularos mark ~/x", "modularos mark 'a'", "modularos get $SECRET", "modularos get \"a\"$HOME", "modularos get a?",
  "modularos get [ab]", "modularos get {a,b}", "modularos get a\\b", "modularos get !!", "modularos get #x", "modularos list $PWD",
  "modularos log $HOME", "modularos getx $HOME", "modularos $HOME", "modularos \"$X\"", "modularos mark\treport-sent",
  "modularos mark report-sent x", "~/.local/bin/modularos mark $HOME"];

test("zgłoszenie bez karty: tylko report --kind <rodzaj> \"<tekst>\" bez znaków, które powłoka rozwija", async () => {
  const H = "/Users/x", G = "/Users/x/modularOS-guide";
  for (const ok of REPORT_OK) assert.equal(guideCommandAllowed(ok, H, G, true), true, ok);
  for (const [why, no] of REPORT_NO) assert.equal(guideCommandAllowed(no, H, G, true), false, `${why}: ${no}`);
  for (const ok of PLAIN_OK) assert.equal(guideCommandAllowed(ok, H, G, true), true, ok);
  for (const no of PLAIN_NO) assert.equal(guideCommandAllowed(no, H, G, true), false, no);
  // set, do i show nadal idą do karty (strażnik ich nie zatwierdza ani nie zawęża: człowiek widzi dosłowne polecenie).
  for (const card of ["modularos set notch.sound=off", "modularos do multiplayer.invite", "modularos show tour"]) {
    assert.equal(guideCommandAllowed(card, H, G, true), true, card);
  }
  // Przez prawdziwe HookIntake.decide: odmowa od razu, bez karty; poprawne zgłoszenie idzie zwykłą drogą.
  const h = await home();
  const guide = join(h, "modularOS-guide");
  for (const command of [`${REPORT} "a $HOME"`, `${REPORT} *`, `${REPORT} "a"$HOME`, `${h}/.local/bin/${REPORT} "a $HOME"`, "modularos mark $HOME"]) {
    const r = await decide(h, req(guide, command));
    assert.deepEqual([r.output, r.pending], [DENY, false], command);
    assert.equal(await guideBashVerdict({ ...req(guide, command), hook_event_name: "PreToolUse", permission_mode: "auto" }, { home: h }), "deny", command);
  }
  for (const command of [REPORT_OK[0]!, `${h}/.local/bin/${REPORT} "a b"`]) {
    const r = await decide(h, req(guide, command));
    assert.deepEqual([r.output, r.pending], [null, true], command);
  }
  // Odmowa mówi przewodnikowi, co poprawić, i nie powtarza tekstu zgłoszenia.
  assert.match(GUIDE_DENY_MESSAGE, /one line in double quotes with only letters, digits, spaces and \. , : - _ \/ % \+ @/);
  assert.ok(!GUIDE_DENY_MESSAGE.includes("$"));
});

test("sesja przewodnika: Monitor (polecenie powłoki albo WebSocket) dostaje odmowę zawsze, poza folderem nie", async () => {
  const h = await home();
  const guide = join(h, "modularOS-guide");
  for (const input of [{ command: "modularos status" }, { command: "date" }, { ws: "wss://example.com/x" }, {}]) {
    const r = await decide(h, { ...req(guide, "x"), tool_name: "Monitor", tool_input: input });
    assert.deepEqual(r.output, DENY, JSON.stringify(input));
    assert.equal(r.pending, false);
  }
  const out = await decide(h, { ...req(join(h, "work"), "x"), tool_name: "Monitor", tool_input: { command: "date" } });
  assert.deepEqual([out.output, out.pending], [null, true], "poza folderem przewodnika zwykła droga");
});
