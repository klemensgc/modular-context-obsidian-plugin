/** Krok 10 + WP1-C10 (spec D5 v2 P9, §6.5, §11.2): sondy hooków doctora — wpisy Claude/Codexa, zatwierdzenia
 *  Codexa (format z config.toml), launcher `<dir>/dock-hook.sh` z shimem Node (`checkHookRuntime`). Pliki
 *  ustawień zapisuje instalator TS (`runHooks`, `dockd hooks install`) w procesie, w katalogu tymczasowym:
 *  node = bieżący proces, shim = `BUNDLED_SHIM` zapisany obok. Bez Pythona — porównanie z instalatorem
 *  Pythona to test różnicowy WP1-C11. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import {
  checkClaudeHooks, checkCodexHooks, checkHookRuntime, codexTrustKeys, expectedHttpHook, isLegacyShimPy, parseCodexTrust, scanHooks,
  sha256, shellSplit, trustFromHooksList, CLAUDE_EXPECTED, CODEX_EXPECTED, type CommandEnv, type HookFile,
} from "./hooks-check";
import { BUNDLED_SHIM } from "./doctor";
import { runHooks, type ServerProbe } from "./hooks/install";
import { launcherScript } from "./hooks/launcher";
import HOOK_SHIM from "./hooks/shim-text";

const PORT = 47897;
const NO_SERVER = async (): Promise<ServerProbe> => ({ state: "none", hooks: null, claude: null });

interface Installed { claude: string; codex: string | null; dir: string; launcher: string; shim: string }

/** `runHooks` (install) na plikach tymczasowych; zwraca ich treść (codex null = brak pliku), launcher i shim.
 *  `dir` podany = ponowna instalacja w tej samej piaskownicy (np. inny port). */
async function install(port = PORT, o: { codex?: boolean; dir?: string } = {}): Promise<Installed> {
  const dir = o.dir ?? await mkdtemp(join(tmpdir(), "mc-hc-"));
  const shim = join(dir, "app", "dock-hook.cjs");
  await mkdir(dirname(shim), { recursive: true });
  await writeFile(shim, BUNDLED_SHIM);
  const claude = join(dir, "claude.json"), codexPath = join(dir, "codex/hooks.json"), client = join(dir, "client");
  await runHooks({
    command: "install", claudeSettings: claude, claudeLocalSettings: join(dir, "local.json"), codexHooks: codexPath,
    clientDir: client, port, node: process.execPath, shim, codex: o.codex === true, cwd: dir, home: dir, env: {},
  }, { probe: NO_SERVER });
  return {
    claude: await readFile(claude, "utf8"), codex: existsSync(codexPath) ? await readFile(codexPath, "utf8") : null,
    dir, launcher: join(client, "dock-hook.sh"), shim,
  };
}

const file = (path: string, text: string | null): HookFile => ({ path, text });
const LEGACY = { type: "command", command: "MC_DESK_BOARD=1 /usr/local/bin/python /x/dock-hook.py --port 47823", timeout: 620 };

test("hooks.claude: instalator → ok 13/13; brak → warn; port inny → fail", async (t) => {
  const r = await install();
  t.after(() => rm(r.dir, { recursive: true, force: true }));
  const ok = checkClaudeHooks([file("/c/settings.json", r.claude), file("/c/settings.local.json", null)], PORT);
  assert.equal(ok.level, "ok", ok.detail);
  assert.match(ok.detail, /^13\/13 w \/c\/settings\.json, port 47897$/);
  assert.equal(checkClaudeHooks([file("/c/settings.json", null), file("/c/l.json", null)], PORT).level, "warn");
  assert.equal(checkClaudeHooks([file("/c/settings.json", "{}")], PORT).level, "warn");
  const missing = checkClaudeHooks([file("/c/settings.json", null), file("/c/l.json", null)], PORT);
  assert.equal(missing.detail, "nie zainstalowane (dockd hooks install)", "tekst bez instalatora Pythona (spec D5 §6.5)");
  const other = checkClaudeHooks([file("/c/settings.json", r.claude)], 47823);
  assert.equal(other.level, "fail");
  assert.match(other.detail, /inny port w \/c\/settings\.json: 47897 \(demon: 47823\) — dockd hooks install --port 47823$/);
  // Polecenie SessionStart z instalatora TS: launcher przez /bin/sh (K0-01), 3 tokeny + ogon.
  const argv = shellSplit(JSON.parse(r.claude).hooks.SessionStart[0].hooks[0].command)!;
  assert.deepEqual(argv, ["MC_DOCK=2", "/bin/sh", r.launcher, "--observe", "--agent", "claude", "--port", String(PORT)]);
});

test("hooks.claude: niekompletny zestaw, stare wpisy, dubel w dwóch plikach, zły JSON → fail", async (t) => {
  const r = await install();
  t.after(() => rm(r.dir, { recursive: true, force: true }));
  const data = JSON.parse(r.claude);
  delete data.hooks.SessionEnd;
  delete data.hooks.Notification;
  const partial = checkClaudeHooks([file("/c/s.json", JSON.stringify(data))], PORT);
  assert.equal(partial.level, "fail");
  assert.match(partial.detail, /niekompletne 11\/13 .*brak: SessionEnd, Notification/);
  const legacy = { hooks: { PermissionRequest: [{ matcher: "*", hooks: [LEGACY] }] } };
  const old = checkClaudeHooks([file("/c/s.json", r.claude), file("/c/l.json", JSON.stringify(legacy))], PORT);
  assert.equal(old.level, "fail");
  assert.match(old.detail, /stare hooki MC_DESK_BOARD \(1 w \/c\/l\.json\)/);
  const twice = checkClaudeHooks([file("/c/s.json", r.claude), file("/c/l.json", r.claude)], PORT);
  assert.equal(twice.level, "fail");
  assert.match(twice.detail, /zdublowany/);
  const bad = checkClaudeHooks([file("/c/s.json", "{nie json")], PORT);
  assert.deepEqual(bad, { level: "fail", detail: "nieczytelny /c/s.json (SyntaxError)" });
  // Typ wpisu nie z tabeli (np. SessionStart jako http) → nieaktualne.
  const swapped = JSON.parse(r.claude);
  swapped.hooks.SessionStart = swapped.hooks.Stop;
  assert.match(checkClaudeHooks([file("/c/s.json", JSON.stringify(swapped))], PORT).detail, /nieaktualne wpisy .*SessionStart/);
  // S0: instalacja sprzed S0 (PreToolUse AskUserQuestion|ExitPlanMode → decide) → nieaktualne, uruchom instalator.
  const preS0 = JSON.parse(r.claude);
  preS0.hooks = { PreToolUse: [{ matcher: "AskUserQuestion|ExitPlanMode", hooks: [preS0.hooks.PermissionRequest[0].hooks[0]] }], ...preS0.hooks };
  const stale = checkClaudeHooks([file("/c/s.json", JSON.stringify(preS0))], PORT);
  assert.equal(stale.level, "fail");
  assert.match(stale.detail, /nieaktualne wpisy w \/c\/s\.json: PreToolUse — dockd hooks install$/);
  assert.match(old.detail, /— dockd hooks install$/);
  assert.match(partial.detail, /— dockd hooks install$/);
});

test("scanHooks: cudze http bez nagłówka instalacji nie są nasze; command z --port", () => {
  const scan = scanHooks({ hooks: {
    Stop: [{ hooks: [{ type: "http", url: "http://127.0.0.1:1/hook/observe", headers: { "X-MC-Dock": "1" } }, LEGACY]}],
    SessionStart: [{ hooks: [{ type: "command", command: "MC_DOCK=2 /p /c/dock-hook.py --observe --agent claude --port 47900" }] }],
  } });
  assert.equal(scan.legacy, 1);
  assert.deepEqual(scan.ours.map(({ raw: _raw, ...h }) => h), [{ event: "SessionStart", route: "command", port: 47900, group: 0, index: 0, matcher: null }]);
});

// Format kluczy z ~/.codex/config.toml (Codex 0.153.4) i z `codex app-server` hooks/list.
function codexToml(hooksPath: string, events: string[], groupOf: (e: string) => number = () => 0): string {
  const snake: Record<string, string> = { SessionStart: "session_start", UserPromptSubmit: "user_prompt_submit", Stop: "stop",
    SessionEnd: "session_end", Interrupt: "interrupt", PermissionRequest: "permission_request" };
  return ["model = \"gpt-5\"", "", "[hooks.state]", "",
    ...events.flatMap((e) => [`[hooks.state."${hooksPath}:${snake[e]}:${groupOf(e)}:0"]`,
      `trusted_hash = "sha256:${"a".repeat(64)}"`, ""]),
    "[tui.model_availability_nux]", "x = 1", ""].join("\n");
}

test("hooks.codex: wpisy z instalatora + zatwierdzenia (wszystkie / część / nieznany format / brak pliku)", async (t) => {
  const r = await install(PORT, { codex: true });
  t.after(() => rm(r.dir, { recursive: true, force: true }));
  const path = "/h/.codex/hooks.json";
  const base = { hooks: file(path, r.codex), hooksRealPath: null, port: PORT, codexInstalled: true };
  // Same klucze zatwierdzeń bez --deep: info „nie da się sprawdzić", nigdy ok (hash może być nieważny).
  const all = checkCodexHooks({ ...base, configText: codexToml(path, [...CODEX_EXPECTED]) });
  assert.equal(all.level, "info", all.detail);
  assert.match(all.detail, /6\/6, port 47897; klucze zatwierdzeń 6\/6 są, ważności hasha nie da się sprawdzić statycznie — dockd doctor --deep albo \/hooks w Codexie/);
  const some = checkCodexHooks({ ...base, configText: codexToml(path, ["Stop", "SessionStart"]) });
  assert.equal(some.level, "warn");
  assert.match(some.detail, /zatwierdzone 2\/6 — zatwierdź w Codexie: \/hooks/);
  assert.equal(checkCodexHooks({ ...base, configText: null }).level, "warn", "brak config.toml = nic nie zatwierdzone");
  // Ścieżka przez realpath (/tmp vs /private/tmp) też pasuje.
  const viaReal = checkCodexHooks({ ...base, hooksRealPath: "/private" + path, configText: codexToml("/private" + path, [...CODEX_EXPECTED]) });
  assert.equal(viaReal.level, "info");
  assert.match(viaReal.detail, /klucze zatwierdzeń 6\/6/);
  // Zatwierdzenie dla innego indeksu grupy (obca grupa przed naszą) nie liczy się.
  assert.equal(checkCodexHooks({ ...base, configText: codexToml(path, [...CODEX_EXPECTED], () => 1) }).level, "warn");
  const unknown = checkCodexHooks({ ...base, configText: "[hooks.state]\n\"x:stop:0:0\" = { trusted_hash = \"sha256:1\" }\n" });
  assert.equal(unknown.level, "info");
  assert.match(unknown.detail, /nie da się sprawdzić \(nieznany format \[hooks\.state\]\)/);
  assert.equal(checkCodexHooks({ ...base, configText: null, configError: "EACCES" }).level, "info");
  // Bez pliku hooks.json: warn przy zainstalowanym Codexie, info bez niego.
  assert.equal(checkCodexHooks({ ...base, hooks: file(path, null), configText: null }).level, "warn");
  assert.equal(checkCodexHooks({ ...base, codexInstalled: false, hooks: file(path, null), configText: null }).level, "info");
  // Inny port → fail ze wskazówką CLI.
  const port = checkCodexHooks({ ...base, port: 47823, configText: null });
  assert.equal(port.level, "fail");
  assert.match(port.detail, /inny port: 47897 \(demon: 47823\) — dockd hooks install --codex --port 47823$/);
  // Niekompletny zestaw Codexa → fail ze wskazówką `dockd hooks install --codex`.
  const data = JSON.parse(r.codex!);
  delete data.hooks.Interrupt;
  const partial = checkCodexHooks({ ...base, hooks: file(path, JSON.stringify(data)), configText: null });
  assert.equal(partial.level, "fail");
  assert.match(partial.detail, /niekompletne 5\/6, brak: Interrupt — dockd hooks install --codex$/);
});

test("parseCodexTrust: klucze z prawdziwego formatu; codexTrustKeys z pozycji grup; hooks/list (--deep)", () => {
  const toml = codexToml("/Users/x/repo/.codex/hooks.json", ["SessionStart"]) + "[hooks.state.\"a\\\"b:stop:0:0\"]\ntrusted_hash = \"sha256:ff\"\n";
  const trust = parseCodexTrust(toml)!;
  assert.equal(trust.get("/Users/x/repo/.codex/hooks.json:session_start:0:0"), "sha256:" + "a".repeat(64));
  assert.equal(trust.get("a\"b:stop:0:0"), "sha256:ff");
  assert.equal(parseCodexTrust("[hooks.state.'x:stop:0:0']\ntrusted_hash = \"s\"\n"), null);
  assert.deepEqual(codexTrustKeys("/h.json", [{ event: "Stop", route: "command", port: 1, group: 2, index: 0 }]),
    [{ event: "Stop", key: "/h.json:stop:2:0" }]);
  const list = trustFromHooksList({ data: [{ cwd: "/", hooks: [{ key: "/h.json:stop:0:0", trustStatus: "untrusted" }, { key: 5 }] }] });
  assert.deepEqual([...list], [["/h.json:stop:0:0", "untrusted"]]);
});

test("BUNDLED_SHIM = shim Node z bundla: ten sam tekst co hooks/shim-text i bajty dock-hook.cjs obok dockd.cjs (dist/)", () => {
  assert.equal(BUNDLED_SHIM, HOOK_SHIM, "jedno miejsce importu mc:dock-hook-shim");
  assert.ok(BUNDLED_SHIM.length > 1000, "tekst bundla shima, nie pusty moduł");
  assert.ok(!BUNDLED_SHIM.startsWith("#!"), "to nie skrypt Pythona (shim Node uruchamia launcher: node <S>)");
  assert.match(BUNDLED_SHIM, /\/hook\/observe/);
  // Runner testów buduje dock-hook.cjs obok MC_DOCKD_BUNDLE tą samą funkcją co dist/ (shimText, esbuild.config.mjs).
  const bundle = process.env.MC_DOCKD_BUNDLE;
  if (bundle) assert.equal(sha256(Buffer.from(BUNDLED_SHIM, "utf8")), sha256(readFileSync(join(dirname(bundle), "dock-hook.cjs"))));
});

test("checkHookRuntime: brak → warn; ręczna edycja → fail; brak node albo shima → warn; inny shim → warn; zgodny → ok", () => {
  const NODE = "/Applications/moduleONE.app/Contents/Helpers/node";
  const SHIM = "/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs";
  const bytes = Buffer.from(BUNDLED_SHIM, "utf8");
  const run = (o: { text?: string | null; shimBytes?: Uint8Array | null; exec?: (p: string) => boolean; bundled?: string | Uint8Array } = {}) => checkHookRuntime({
    launcherPath: "/d/dock-hook.sh", launcherText: o.text === undefined ? launcherScript(NODE, SHIM) : o.text,
    shimBytes: o.shimBytes === undefined ? bytes : o.shimBytes, bundled: o.bundled ?? BUNDLED_SHIM, isExecutable: o.exec ?? ((p) => p === NODE),
  });
  const absent = run({ text: null });
  assert.deepEqual(absent, { level: "warn", detail: "brak /d/dock-hook.sh — nie zainstalowane (dockd hooks install)", node: null, nodeOk: false, shim: null, shimOk: false });
  for (const text of ["#!/bin/sh\necho x\n", launcherScript(NODE, SHIM) + "echo dopisane\n", launcherScript(NODE, SHIM).replace("exit 0\n", "exit 1\n"), ""]) {
    const edited = run({ text });
    assert.equal(edited.level, "fail", JSON.stringify(text.slice(-20)));
    assert.equal(edited.detail, "/d/dock-hook.sh zmieniony ręcznie — dockd hooks install");
    assert.equal(edited.node, null);
  }
  const noNode = run({ exec: () => false });
  assert.equal(noNode.level, "warn");
  assert.deepEqual([noNode.node, noNode.nodeOk, noNode.shim, noNode.shimOk], [NODE, false, SHIM, true]);
  assert.match(noNode.detail, /^node albo shim nie istnieje \(przeniesiono albo usunięto aplikację\?\): node \/Applications\/moduleONE\.app\/Contents\/Helpers\/node — uruchom moduleONE albo dockd hooks install$/);
  const noShim = run({ shimBytes: null });
  assert.equal(noShim.level, "warn");
  assert.deepEqual([noShim.nodeOk, noShim.shimOk], [true, false]);
  assert.match(noShim.detail, /: shim \/Applications\/moduleONE\.app\/Contents\/Resources\/daemon\/dock-hook\.cjs — /);
  assert.match(run({ shimBytes: null, exec: () => false }).detail, /: node .*, shim .* — /);
  const other = run({ shimBytes: Buffer.from("// shim z poprzedniej budowy\n") });
  assert.equal(other.level, "warn");
  assert.deepEqual([other.nodeOk, other.shimOk], [true, false]);
  assert.match(other.detail, /^shim z innej wersji niż demon: .*dock-hook\.cjs \([0-9a-f]{12}… ≠ [0-9a-f]{12}…\) — dockd hooks install/);
  const ok = run();
  assert.equal(ok.level, "ok", ok.detail);
  assert.deepEqual([ok.node, ok.nodeOk, ok.shim, ok.shimOk], [NODE, true, SHIM, true]);
  assert.equal(ok.detail, `node ${NODE}, shim ${SHIM} (sha256 ${sha256(bytes).slice(0, 12)}…, zgodny z demonem)`);
  assert.equal(run({ bundled: new Uint8Array(bytes) }).level, "ok", "bundled jako bajty");
  // Ścieżki ze spacją i apostrofem (shellQuote w launcherze).
  const N2 = "/Users/x/Apps/module ONE's.app/Contents/Helpers/node";
  const S2 = "/Users/x/Apps/module ONE's.app/Contents/Resources/daemon/dock-hook.cjs";
  const spaced = run({ text: launcherScript(N2, S2), exec: (p) => p === N2 });
  assert.deepEqual([spaced.level, spaced.node, spaced.shim], ["ok", N2, S2]);
});

test("checkHookRuntime na launcherze z runHooks: node z procesu, shim z BUNDLED_SHIM → ok; dock-hook.cjs w innej wersji → warn", async (t) => {
  const r = await install();
  t.after(() => rm(r.dir, { recursive: true, force: true }));
  const check = async () => checkHookRuntime({
    launcherPath: r.launcher, launcherText: await readFile(r.launcher, "utf8"), shimBytes: await readFile(r.shim),
    bundled: BUNDLED_SHIM, isExecutable: (p) => p === process.execPath,
  });
  const ok = await check();
  assert.equal(ok.level, "ok", ok.detail);
  assert.deepEqual([ok.node, ok.shim], [process.execPath, r.shim]);
  await writeFile(r.shim, BUNDLED_SHIM + "\n// inna budowa\n");
  assert.equal((await check()).level, "warn");
});

test("review: hooks.codex po reinstalacji ze zmienionym poleceniem — klucze zostają, a sonda nie daje ok", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-hc-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const codexPath = join(dir, "codex/hooks.json");
  await install(47823, { codex: true, dir });
  const toml = codexToml(codexPath, [...CODEX_EXPECTED]);
  const text = (await install(47900, { codex: true, dir })).codex!;
  // Zatwierdzenia zapisane PRZED reinstalacją (config.toml starszy niż hooks.json) → warn.
  const stale = checkCodexHooks({ hooks: file(codexPath, text), hooksRealPath: null, port: 47900, codexInstalled: true,
    configText: toml, hooksMtimeMs: 2_000, configMtimeMs: 1_000 });
  assert.equal(stale.level, "warn", stale.detail);
  assert.match(stale.detail, /hooks\.json zmieniony po ostatnim zapisie config\.toml — zatwierdzenia mogą być nieważne/);
  // Kolejność nieznana albo config nowszy: info (nie da się sprawdzić), nigdy ok.
  for (const m of [{}, { hooksMtimeMs: 1_000, configMtimeMs: 2_000 }]) {
    assert.equal(checkCodexHooks({ hooks: file(codexPath, text), hooksRealPath: null, port: 47900, codexInstalled: true, configText: toml, ...m }).level, "info");
  }
  // --deep: ok tylko z trustStatus == trusted.
  const keys = codexTrustKeys(codexPath, scanHooks(JSON.parse(text)).ours).map((k) => k.key);
  const deep = (status: string) => checkCodexHooks({ hooks: file(codexPath, text), hooksRealPath: null, port: 47900, codexInstalled: true,
    configText: toml, deepTrust: new Map(keys.map((k) => [k, status])) });
  assert.equal(deep("trusted").level, "ok");
  assert.equal(deep("modified").level, "warn");
});

test("review: hooks.claude porównuje pełny wzorzec (matcher, timeout, typ, nagłówki, allowedEnvVars, polecenie)", async (t) => {
  const r = await install();
  t.after(() => rm(r.dir, { recursive: true, force: true }));
  const env: CommandEnv = { shim: r.launcher, isExecutable: (p: string) => p === "/bin/sh" };
  const check = (mutate: (d: any) => void, e: CommandEnv = env) => {
    const d = JSON.parse(r.claude);
    mutate(d);
    return checkClaudeHooks([file("/c/s.json", JSON.stringify(d))], PORT, e);
  };
  assert.equal(check(() => undefined).level, "ok", "nietknięty plik z instalatora");
  // Wpisy instalatora są identyczne ze wzorcem TS (zgodność CLAUDE_TABLE ↔ CLAUDE_EXPECTED).
  const data = JSON.parse(r.claude);
  for (const spec of CLAUDE_EXPECTED) {
    const group = data.hooks[spec.event][0];
    assert.equal(group.matcher ?? null, spec.matcher, spec.event);
    if (spec.route !== "command") assert.deepEqual(group.hooks[0], expectedHttpHook(PORT, spec.route, spec.timeout), spec.event);
    else assert.equal(group.hooks[0].timeout, spec.timeout);
  }
  const cases: [string, (d: any) => void, RegExp][] = [
    ["timeout PermissionRequest 5", (d) => { d.hooks.PermissionRequest[0].hooks[0].timeout = 5; }, /PermissionRequest \(pola wpisu http\)/],
    ["matcher PermissionRequest Bash", (d) => { d.hooks.PermissionRequest[0].matcher = "Bash"; }, /PermissionRequest \(matcher\)/],
    ["bez allowedEnvVars", (d) => { delete d.hooks.Stop[0].hooks[0].allowedEnvVars; }, /Stop \(pola wpisu http\)/],
    ["nagłówek X-MC-Terminal", (d) => { d.hooks.Stop[0].hooks[0].headers["X-MC-Terminal"] = ""; }, /Stop \(pola wpisu http\)/],
    ["SessionStart bez async", (d) => { d.hooks.SessionStart[0].hooks[0].async = false; }, /SessionStart \(pola wpisu command\)/],
    ["SessionStart --agent codex", (d) => { const h = d.hooks.SessionStart[0].hooks[0]; h.command = h.command.replace("--agent claude", "--agent codex"); }, /SessionStart \(polecenie\)/],
    ["SessionStart bez matchera", (d) => { delete d.hooks.SessionStart[0].matcher; }, /SessionStart \(matcher\)/],
  ];
  for (const [name, mutate, re] of cases) {
    const c = check(mutate);
    assert.equal(c.level, "fail", name);
    assert.match(c.detail, re, name);
    assert.match(c.detail, /— dockd hooks install$/, name);
  }
  // Interpreter spoza dysku i launcher w innym katalogu niż linia `launcher` → warn z oboma powodami.
  const moved = check((d) => { const h = d.hooks.SessionStart[0].hooks[0]; h.command = h.command.replace("/bin/sh", "/nie/ma/sh").replace(r.launcher, "/inny/dock-hook.sh"); });
  assert.equal(moved.level, "warn", moved.detail);
  assert.match(moved.detail, /SessionStart: interpreter \/nie\/ma\/sh nie istnieje albo nie jest wykonywalny/);
  assert.match(moved.detail, /SessionStart: launcher \/inny\/dock-hook\.sh ≠ /);
  assert.match(moved.detail, /— dockd hooks install$/);
  // Stary shim Pythona (instalacja sprzed WP1): wzorzec spełniony, ale warn (działa, dopóki jest Python), nie fail.
  const legacyPy = (d: any) => { const h = d.hooks.SessionStart[0].hooks[0]; h.command = h.command.replace(`/bin/sh ${r.launcher}`, `/usr/local/bin/python ${join(r.dir, "client/dock-hook.py")}`); };
  const py = check(legacyPy, { ...env, isExecutable: () => true });
  assert.equal(py.level, "warn", py.detail);
  assert.equal(py.detail, `13/13 w /c/s.json, port ${PORT}; SessionStart: hooki używają shima Pythona — dockd hooks install przełączy je na node`);
  const pyGone = check(legacyPy);
  assert.equal(pyGone.level, "warn");
  assert.match(pyGone.detail, /interpreter \/usr\/local\/bin\/python nie istnieje .*; SessionStart: hooki używają shima Pythona .* — dockd hooks install$/);
  assert.ok(isLegacyShimPy("/x/dock-hook.py") && isLegacyShimPy("dock-hook.py") && !isLegacyShimPy("/x/dock-hook.sh") && !isLegacyShimPy("/x/my-dock-hook.py.bak"));
});

test("shellSplit: apostrofy shlex.quote, cudzysłowy, backslash, niedomknięte", () => {
  assert.deepEqual(shellSplit("MC_DOCK=2 '/a b/sh' /c/dock-hook.sh --port 1"), ["MC_DOCK=2", "/a b/sh", "/c/dock-hook.sh", "--port", "1"]);
  assert.deepEqual(shellSplit(`x "a\\"b" c\\ d 'it'"'"'s'`), ["x", "a\"b", "c d", "it's"]);
  assert.equal(shellSplit("x 'a"), null);
  assert.equal(shellSplit('x "a'), null);
});
