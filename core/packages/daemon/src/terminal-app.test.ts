/** terminal-app.ts (krok 11): atrapa runnera osascript — żadnego prawdziwego Terminala w testach. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostCmdValue } from "@mc/shared";
import {
  attachCommand, classifyOsa, osaArgs, parseTabList, resumeCommand, SCRIPTS, screenEditorShows, screenHasEmptyPrompt, screenLines, screenPromptState, shq,
  TERMINAL_APP_SUBMIT_TEXT, TerminalApp, OSA_LIMIT, OSA_NO_HOST, OSA_TIMEOUT_MS, type OsaResult,
} from "./terminal-app";
import { hostOsaRunner } from "./host-osa";

const RS = "\x1e";
const US = "\x1f";
const ok = (stdout: string): OsaResult => ({ stdout: stdout + "\n", stderr: "", code: 0, killed: false });
const fail = (stderr: string, code = 1): OsaResult => ({ stdout: "", stderr, code, killed: false });

function recorder(results: OsaResult[]) {
  const calls: { args: string[]; timeoutMs: number }[] = [];
  const run = async (args: string[], timeoutMs: number) => { calls.push({ args, timeoutMs }); return results.shift() ?? ok("notfound"); };
  return { calls, run };
}

/** Treść skryptu (linie po -e) i argv (po --). */
function split(args: string[]): { script: string[]; argv: string[] } {
  const script: string[] = [];
  let i = 0;
  for (; i < args.length; i++) {
    if (args[i] === "--") { i++; break; }
    assert.equal(args[i], "-e");
    script.push(args[++i]);
  }
  return { script, argv: args.slice(i) };
}

const EMPTY = ["Witaj", "", "──────────", "❯ ", "──────────", "  ? for shortcuts"];

test("skrypty są stałe: tekst, tty i polecenie wyłącznie w argv; tekst bez quoted form", async () => {
  const evil = `x" & (do shell script "rm -rf ~") & "'$(id)\`id\``;
  const { calls, run } = recorder([ok("sent"), ok("ok" + US + "/dev/ttys123")]);
  const ta = new TerminalApp({ run });
  assert.equal(await ta.sendToTab("/dev/ttys004", evil, "ekran"), "sent");
  await ta.openInNewWindow("cd '/tmp' && '/bin/claude' -r 0");
  const send = split(calls[0].args);
  assert.deepEqual(send.script, [...SCRIPTS.send]);
  assert.deepEqual(send.argv, ["/dev/ttys004", evil, "ekran", ""], "bez przypięcia okna: pusty 4. argument");
  assert.ok(!send.script.join("\n").includes("quoted form"), "TUI: bez quoted form of");
  assert.ok(send.script.some((l) => l.includes("set ttyList to tty of tabs of window id winNo")), "tty kart okna jednym zapytaniem, okno po window id");
  assert.ok(send.script.some((l) => l.includes("if item p of ttyList is wanted then return {winNo, p}")), "karta po tty → (window id, numer karty)");
  assert.ok(![...SCRIPTS.read, ...SCRIPTS.send, ...SCRIPTS.focus, ...SCRIPTS.list].some((l) => /\bof t\b|\bin t\b|set t to/.test(l)), "karta nigdy w zmiennej (contents of <zmienna> = dereferencja)");
  assert.ok(send.script.some((l) => l.includes("in tab tabNo of window id winNo")), "okno po window id");
  assert.ok(!send.script.join("\n").includes("repeat with w in windows"));
  assert.equal(calls[0].timeoutMs, 5000);
  const open = split(calls[1].args);
  assert.deepEqual(open.script, [...SCRIPTS.open]);
  assert.ok(!open.script.some((l) => / in t\b/.test(l) && l.includes("do script")), "nowe okno: do script bez in");
  for (const script of Object.values(SCRIPTS)) for (const line of script) assert.ok(!line.includes(evil));
});

test("tekst zaczynający się od „-” nie jest opcją osascript (argv po --)", () => {
  assert.deepEqual(osaArgs(["return 1"], ["-x"]), ["-e", "return 1", "--", "-x"]);
  assert.deepEqual(osaArgs(["return 1"]), ["-e", "return 1"]);
});

test("listTabs: jeden osascript, parser RS/US, bez custom title; zniekształcony rekord unieważnia CAŁĄ listę", async () => {
  const rec = (...f: string[]) => f.join(US);
  const good = [rec("35885", "1", "/dev/ttys001", "true", "1"), rec("35903", "2", "/dev/ttys006", "false", "2")];
  const { calls, run } = recorder([
    ok("ok" + RS + good.join(RS) + RS),
    ok("ok" + RS + [good[0], rec("35903", "2", "/dev/ttys006", "false", "2", "tytuł")].join(RS) + RS),
  ]);
  const ta = new TerminalApp({ run });
  const r = await ta.listTabs();
  assert.equal(calls.length, 1);
  assert.deepEqual(split(calls[0].args).argv, []);
  assert.deepEqual(r, { ok: true, tabs: [
    { windowId: 35885, tab: 1, tty: "/dev/ttys001", selected: true, windowIndex: 1 },
    { windowId: 35903, tab: 2, tty: "/dev/ttys006", selected: false, windowIndex: 2 },
  ] });
  assert.deepEqual(await ta.listTabs(), { ok: false, error: "error" }, "6 pól → cała lista odrzucona");
  assert.equal(parseTabList("garbage"), null);
  assert.deepEqual(parseTabList("ok" + RS), []);
  for (const bad of [rec("x", "1", "/dev/ttys007", "true", "3"), rec("1", "1", "/dev/pts/1", "true", "3"), rec("1", "1", "/dev/ttys007", "maybe", "3"), rec("1", "1", "/dev/ttys007", "true")]) {
    assert.equal(parseTabList("ok" + RS + bad + RS), null, bad);
  }
  // Review: tytuł karty (dane spoza Terminala) nie trafia do wyjścia — RS/US z tytułu nie podrobią rekordu.
  assert.ok(!SCRIPTS.list.join("\n").includes("custom title"));
});

test("sendToTab: znak sterujący / niewidoczny (C0, C1, U+2028, bidi) → bad-text bez osascript", async () => {
  const { calls, run } = recorder([]);
  const ta = new TerminalApp({ run });
  for (const t of ["a\u0000b", "a\nb", "a\tb", "a\u009bb", "a\u2028b", "a\u202eb"]) assert.equal(await ta.sendToTab("/dev/ttys004", t, "ekran"), "bad-text", JSON.stringify(t));
  assert.equal(calls.length, 0);
});

test("screenPromptState: pusty edytor, szkic, edytor wieloliniowy (wklejka), brak ramki", () => {
  assert.equal(screenPromptState(EMPTY), "empty");
  assert.equal(screenPromptState(["──────────", "❯ szkic", "──────────"]), "draft");
  assert.equal(screenPromptState(["──────────", "❯ linia 1", "  linia 2", "──────────"]), "draft");
  assert.equal(screenPromptState(["──────────", "❯ ", "", "──────────"]), "draft", "pusta pierwsza linia, ale edytor ma dwie");
  assert.equal(screenPromptState(["Czy pozwolić?", "❯ 1. Yes", "  2. No"]), "unknown", "dialog bez ramki edytora");
  assert.equal(screenPromptState(["coś"]), "unknown");
});

test("readTab: CRLF/CR, dopełnienie pustymi liniami, ostatnie 40; puste linie wewnątrz zostają", async () => {
  const pad = "\n".repeat(25);
  const raw = ["stara linia", "", ...EMPTY].join("\r\n") + pad;
  const { run } = recorder([ok("ok" + RS + "35885" + RS + raw), ok("ok" + RS + raw), ok("ok" + RS + "x1" + RS + raw)]);
  const ta = new TerminalApp({ run });
  const r = await ta.readTab("/dev/ttys004");
  assert.ok(r.ok);
  if (!r.ok) return;
  assert.equal(r.windowId, 35885, "okno karty z odczytu (przypięcie wysyłki)");
  assert.deepEqual(await ta.readTab("/dev/ttys004"), { ok: false, error: "error" }, "bez window id — wyjście zniekształcone");
  assert.deepEqual(await ta.readTab("/dev/ttys004"), { ok: false, error: "error" }, "window id nie z cyfr");
  assert.equal(r.raw, raw, "surowy ekran bez prefiksu i bez \\n dodanego przez osascript");
  assert.deepEqual(r.lines, ["stara linia", "", ...EMPTY]);
  assert.deepEqual(r.nonEmpty, ["stara linia", ...EMPTY.filter((l) => l)]);
  const long = Array.from({ length: 60 }, (_, i) => `l${i}`).join("\n");
  assert.equal(screenLines(long).lines.length, 40);
  assert.equal(screenLines(long).lines[0], "l20");
  assert.deepEqual(screenLines("a\rb\r\nc\n\n  \n").lines, ["a", "b", "c"]);
});

test("reguła ekranu (hasEmptyClaudePromptOnScreen): pusty tak; szkic, wieloliniowy, dialog, shell ❯, brak ramki — nie", () => {
  assert.equal(screenHasEmptyPrompt(EMPTY), true);
  assert.equal(screenHasEmptyPrompt(["──────────", "❯", "──────────"]), true);
  for (const lines of [
    ["──────────", "❯ szkic roboczy", "──────────", "  ? for shortcuts"],
    ["──────────", "❯ pierwsza", "  druga linia", "──────────"],
    ["Czy zezwolić?", "❯ 1. Yes", "  2. No"],
    ["~/projekt", "❯", ""],
    ["~/projekt", "❯ ls"],
    ["❯", "──────────"],
    ["tylko tekst"],
    [],
  ]) assert.equal(screenHasEmptyPrompt(lines), false, JSON.stringify(lines));
  // Najniższa linia z ❯ decyduje: stara ramka wyżej nie ratuje dialogu niżej.
  assert.equal(screenHasEmptyPrompt([...EMPTY, "Czy zezwolić?", "❯ 1. Yes"]), false);
});

test("błędy: -1743 → tcc (lastTcc denied), -600 → not-running, notfound, changed, timeout, ENOENT", async () => {
  const { run } = recorder([
    fail("123:456: execution error: Not authorized to send Apple events to Terminal. (-1743)"),
    fail("execution error: Application isn’t running. (-600)"),
    ok("notfound"),
    ok("changed"),
    { stdout: "", stderr: "", code: null, killed: true },
    { stdout: "", stderr: "", code: null, killed: false, spawnError: "ENOENT" },
    ok("not-running"),
  ]);
  const ta = new TerminalApp({ run });
  assert.equal(ta.lastTcc, "not-checked");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", ""), "tcc");
  assert.equal(ta.lastTcc, "denied");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", ""), "not-running");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", ""), "notfound");
  assert.equal(ta.lastTcc, "ok", "notfound = Terminal odpowiedział, zgoda jest");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", ""), "changed");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", ""), "timeout");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", ""), "error");
  assert.equal(await ta.focusTab("/dev/ttys004"), "not-running");
  assert.equal(classifyOsa(fail("bez numeru")).ok, false);
});

test("focusTab: weryfikacja w Node (front = karta z tym tty); zły tty bez osascript", async () => {
  const { calls, run } = recorder([ok(["ok", "35885", "/dev/ttys004"].join(US)), ok(["ok", "35885", "/dev/ttys009"].join(US))]);
  const ta = new TerminalApp({ run });
  assert.equal(await ta.focusTab("/dev/ttys004"), "focused");
  assert.equal(await ta.focusTab("/dev/ttys004"), "mismatch");
  assert.equal(await ta.focusTab("ttys004; rm"), "notfound");
  assert.equal(calls.length, 2);
  const s = split(calls[0].args).script.join("\n");
  assert.match(s, /set miniaturized of window id winNo to false/);
  assert.ok(s.indexOf("miniaturized") < s.indexOf("activate"), "zminimalizowane okno wraca przed aktywacją");
  assert.match(s, /set selected of tab tabNo of window id winNo to true/);
  assert.match(s, /set index of window id winNo to 1/);
  assert.ok(s.indexOf("set selected of tab") < s.indexOf("set index of window") && s.indexOf("set index of window") < s.indexOf("activate"), "karta wybrana, okno na wierzch, potem aktywacja");
  assert.match(s, /activate/);
});

test("probeTcc: count windows tylko, gdy Terminal działa; denied/not-running/ok", async () => {
  const { calls, run } = recorder([ok("ok3"), ok("not-running"), fail("x (-1743)")]);
  const ta = new TerminalApp({ run });
  assert.equal(await ta.probeTcc(), "ok");
  assert.equal(await ta.probeTcc(), "not-running");
  assert.equal(await ta.probeTcc(), "denied");
  assert.match(split(calls[0].args).script.join("\n"), /^if running of application "Terminal" is false then return "not-running"$/m);
});

test("openInNewWindow: znak sterujący w poleceniu odrzucony bez osascript; tty z wyniku", async () => {
  const { calls, run } = recorder([ok("ok" + US + "/dev/ttys321")]);
  const ta = new TerminalApp({ run });
  assert.deepEqual(await ta.openInNewWindow("echo a\necho b"), { ok: false, error: "error" });
  assert.equal(calls.length, 0);
  assert.deepEqual(await ta.openInNewWindow("echo ok"), { ok: true, tty: "/dev/ttys321" });
});

function sh(cmd: string): Promise<string> {
  return new Promise((resolve, reject) => execFile("/bin/sh", ["-c", cmd], (e, out) => (e ? reject(e) : resolve(out))));
}

test("shq + resumeCommand/attachCommand: tura przez /bin/sh dla cwd ze spacją, \", ', $, backtickiem; \\n odrzucony", async () => {
  for (const s of ["/tmp/a b", `/tmp/q"uote`, "/tmp/it's", "/tmp/$HOME", "/tmp/`id`", "/tmp/mix 'a' \"b\" $(x) `y` \\z"]) {
    assert.equal(await sh(`printf %s ${shq(s)}`), s);
  }
  const sid = "11111111-2222-4333-8444-555555555555";
  const cmd = resumeCommand("/tmp/it's $dir", "/Users/x/.local/bin/claude", sid)!;
  assert.equal(cmd, `cd '/tmp/it'\\''s $dir' && '/Users/x/.local/bin/claude' -r ${sid}`);
  assert.equal(resumeCommand("/tmp/a\nb", "/bin/claude", sid), null);
  assert.equal(resumeCommand("relative", "/bin/claude", sid), null);
  assert.equal(resumeCommand("/tmp", "claude", sid), null);
  assert.equal(resumeCommand("/tmp", "/bin/claude", "x; rm -rf /"), null);
  assert.equal(attachCommand("/bin/claude", "1a2b3c4d"), "'/bin/claude' attach 1a2b3c4d");
  assert.equal(attachCommand("/bin/claude", "1a2b; id"), null);
  assert.equal(attachCommand("/bin/claude", "abc"), null);
  assert.equal(attachCommand("/bin/claude", "-abc"), null, "shortId od „-” = opcja CLI");
  assert.equal(attachCommand("/bin/claude", "--help"), null);
  assert.equal(attachCommand("/bin/claude", "a-bc"), "'/bin/claude' attach a-bc");
});

test("sendToTab: przypięcie okna (4. argument = window id z odczytu), skrypt sprawdza okno przed porównaniem ekranu; zły windowId bez osascript", async () => {
  const { calls, run } = recorder([ok("sent"), ok("changed")]);
  const ta = new TerminalApp({ run });
  assert.equal(await ta.sendToTab("/dev/ttys004", TERMINAL_APP_SUBMIT_TEXT, "ekran", 35885), "sent");
  assert.deepEqual(split(calls[0].args).argv, ["/dev/ttys004", "", "ekran", "35885"], "pusty tekst = sam Enter (druga faza)");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", "ekran", 1), "changed", "karta w innym oknie = changed (skrypt)");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", "ekran", -1), "notfound");
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", "ekran", 1.5), "notfound");
  assert.equal(calls.length, 2);
  const script = SCRIPTS.send.join("\n");
  assert.ok(script.indexOf("item 4 of argv") < script.indexOf("contents of tab tabNo"), "okno sprawdzane przed ekranem");
  assert.ok(script.indexOf("contents of tab tabNo") < script.indexOf("considering case") && script.indexOf("considering case") < script.indexOf("do script"), "ekran porównany (z wielkością liter) przed do script");
  assert.equal(TERMINAL_APP_SUBMIT_TEXT, "", "druga faza: sam Enter (do script \"\")");
  assert.ok(SCRIPTS.read.some((l) => l.includes("(winNo as text)")), "odczyt zwraca window id");
});

test("reguły ekranu w demonie: podpowiedź świeżej sesji tylko z flagą; edytor z naszym tekstem po zawinięciu", () => {
  const hint = ["──────────", '❯ Try "how does notes-summary.md" work?"', "──────────", "  ⏵⏵ auto mode on (shift+tab to cycle)"];
  assert.equal(screenHasEmptyPrompt(hint), false);
  assert.equal(screenHasEmptyPrompt(hint, { freshSessionHint: true }), true);
  assert.equal(screenPromptState(hint), "draft", "po wysyłce podpowiedź nie jest pustym edytorem");
  const wrapped = ["──────────", "❯ Odpowiedz jednym słowem: ok, ale najpierw", "  przeczytaj README", "──────────"];
  assert.equal(screenEditorShows(wrapped, "Odpowiedz jednym słowem: ok, ale najpierw przeczytaj README"), true);
  assert.equal(screenEditorShows(wrapped, "Odpowiedz jednym słowem: ok"), false);
});

// ── WP1-C9: wykonawca z hosta moduleONE (spec D5 v2 §9.2) ─────────────────────────────────────────

/** Rejestr-atrapa: host `moduleone` z kolejką odpowiedzi (null = brak wyniku, Error = wyjątek). */
function fakeRegistry() {
  const calls: { argv: string[]; timeoutMs: number }[] = [];
  const replies: (HostCmdValue["osa"] | null | Error)[] = [];
  const state = { present: true };
  const host = {
    osa: async (argv: string[], timeoutMs: number) => {
      calls.push({ argv, timeoutMs });
      const r = replies.shift() ?? null;
      if (r instanceof Error) throw r;
      return r;
    },
  };
  return { calls, replies, state, registry: { osaHost: () => (state.present ? host : null) } };
}

test("runner z hosta: wynik -1743 → tcc (lastTcc denied); skrypt spakowany w jeden -e, dane i limit czasu jak lokalnie", async () => {
  const f = fakeRegistry();
  f.replies.push({ stdout: "", stderr: "execution error: Not authorized to send Apple events to Terminal. (-1743)\n", code: 1, killed: false });
  const ta = new TerminalApp({ run: hostOsaRunner(f.registry) });
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", "ekran"), "tcc");
  assert.equal(ta.lastTcc, "denied");
  assert.deepEqual(f.calls[0], { argv: ["-e", SCRIPTS.send.join("\n"), "--", "/dev/ttys004", "x", "ekran", ""], timeoutMs: OSA_TIMEOUT_MS.send });
  f.replies.push(ok(["ok", "35885", "/dev/ttys004"].join(US)));
  assert.equal(await ta.focusTab("/dev/ttys004"), "focused");
  assert.equal(ta.lastTcc, "ok");
  assert.deepEqual(f.calls[1].argv, ["-e", SCRIPTS.focus.join("\n"), "--", "/dev/ttys004"]);
  assert.equal(f.calls[1].timeoutMs, OSA_TIMEOUT_MS.focus);
});

test("runner z hosta: NO_HOST → error i log host:none (bez hosta, bez wyniku, wyjątek hosta); lastTcc bez zmian", async () => {
  const f = fakeRegistry();
  const logs: Record<string, unknown>[] = [];
  const ta = new TerminalApp({ run: hostOsaRunner(f.registry), log: (event, fields) => logs.push({ event, ...fields }) });
  f.state.present = false;
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", "ekran"), "error");
  assert.deepEqual(logs[logs.length - 1], { event: "terminal-app.failure", op: "send", error: "error", osa: null, host: "none" });
  assert.equal(f.calls.length, 0);
  f.state.present = true;
  f.replies.push(null);
  assert.equal(await ta.probeTcc(), "error", "host bez wyniku (rozłączenie, limit czasu)");
  f.replies.push(new Error("boom"));
  assert.deepEqual(await ta.listTabs(), { ok: false, error: "error" }, "wyjątek hosta");
  assert.deepEqual(await ta.openInNewWindow("echo ok"), { ok: false, error: "error" });
  assert.equal(logs.filter((l) => l.host === "none").length, 4);
  assert.equal(ta.lastTcc, "not-checked", "brak aplikacji to nie odmowa zgody");
  const raw = await hostOsaRunner({ osaHost: () => null })(["-e", "return 1"], 1000);
  assert.deepEqual(raw, { stdout: "", stderr: "", code: null, killed: false, spawnError: OSA_NO_HOST });
  assert.equal(OSA_NO_HOST, "NO_HOST");
});

test("runner z hosta: argv poza limitami → OSA_LIMIT bez wywołania hosta (ogromny ekran w send), log limit:true", async () => {
  const f = fakeRegistry();
  const logs: Record<string, unknown>[] = [];
  const ta = new TerminalApp({ run: hostOsaRunner(f.registry), log: (event, fields) => logs.push({ event, ...fields }) });
  assert.equal(await ta.sendToTab("/dev/ttys004", "x", "e".repeat(70_000)), "error");
  assert.equal(f.calls.length, 0);
  assert.deepEqual(logs[logs.length - 1], { event: "terminal-app.failure", op: "send", error: "error", osa: null, limit: true });
  assert.deepEqual(await ta.osa(["-e", "x"], 10_001), { stdout: "", stderr: "", code: null, killed: false, spawnError: OSA_LIMIT });
  assert.deepEqual(await ta.osa(["/tmp/skrypt.scpt"], 1000), { stdout: "", stderr: "", code: null, killed: false, spawnError: OSA_LIMIT });
  assert.equal(f.calls.length, 0);
});

test("TerminalApp.osa: surowy wykonawca tej instancji (bez klasyfikacji, bez lastTcc); wyjątek wykonawcy → EXEC", async () => {
  const { calls, run } = recorder([fail("x (-1743)")]);
  const ta = new TerminalApp({ run });
  assert.deepEqual(await ta.osa(["-e", "return 1"], 1234), fail("x (-1743)"));
  assert.deepEqual(calls, [{ args: ["-e", "return 1"], timeoutMs: 1234 }]);
  assert.equal(ta.lastTcc, "not-checked");
  const thrower = new TerminalApp({ run: () => { throw new Error("spawn"); } });
  assert.deepEqual(await thrower.osa(["-e", "x"], 10), { stdout: "", stderr: "", code: null, killed: false, spawnError: "EXEC" });
  assert.equal(await thrower.probeTcc(), "error");
});

// ── Adresowanie karty po tty (specyfikacja zachowania) ──────────────────────────────────────────────

const TAB_SCRIPTS = { read: SCRIPTS.read, focus: SCRIPTS.focus, send: SCRIPTS.send } as const;
const NOT_RUNNING_GUARD = 'if running of application "Terminal" is false then return "not-running"';

test("skrypty karty: najpierw sprawdzenie, czy Terminal działa (bez uruchamiania), potem szukanie po tty z argv 1", () => {
  for (const [name, script] of Object.entries(TAB_SCRIPTS)) {
    const text = script.join("\n");
    const guard = script.indexOf(NOT_RUNNING_GUARD);
    const firstTell = script.findIndex((l) => l.includes('tell application "Terminal"'));
    assert.ok(guard >= 0, name);
    assert.ok(guard < script.indexOf("set hit to tabLocation(item 1 of argv)"), `${name}: strażnik przed szukaniem`);
    assert.ok(guard < firstTell, `${name}: strażnik przed pierwszym tell`);
    assert.match(text, /^if hit is missing value then return "notfound"$/m, name);
    assert.equal(script.filter((l) => l === "on tabLocation(wanted)").length, 1, `${name}: jeden lokalizator`);
  }
  assert.ok(SCRIPTS.list.indexOf(NOT_RUNNING_GUARD) >= 0 && SCRIPTS.list.indexOf(NOT_RUNNING_GUARD) < SCRIPTS.list.findIndex((l) => l.includes('tell application "Terminal"')));
  assert.equal(SCRIPTS.probe[0], NOT_RUNNING_GUARD, "sonda: strażnik jako pierwsza linia");
});

test("okna wyłącznie po id: bez indeksu okna, bez referencji z iteracji po oknach, karta nigdy w zmiennej", () => {
  for (const [name, script] of Object.entries({ ...TAB_SCRIPTS, list: SCRIPTS.list })) {
    const text = script.join("\n");
    assert.ok(!/repeat with \w+ in (every )?windows?\b/.test(text), `${name}: bez repeat with … in windows`);
    assert.ok(!/\bwindow (?!id\b)\w/.test(text.replace(/\bfront window\b/g, "")), `${name}: każde okno przez „window id”`);
    assert.ok(!/\bwhose\b/.test(text), `${name}: bez whose (wynik = referencja karty)`);
    for (const line of script) {
      assert.ok(!/^set \w+ to (a reference to |first |last )?tab\b/.test(line), `${name}: karta w zmiennej: ${line}`);
      assert.ok(!/\bcontents of (?!tab tabNo of window id winNo\b)/.test(line), `${name}: contents tylko z pełnym wyrażeniem karty: ${line}`);
    }
  }
});

test("błędy pojedynczego okna pomijane, -1743 (zgoda Automatyzacji) zawsze przechodzi dalej", () => {
  for (const [name, script] of Object.entries({ ...TAB_SCRIPTS, list: SCRIPTS.list })) {
    const handlers = script.map((l, i) => [l, i] as const).filter(([l]) => l.startsWith("on error"));
    assert.ok(handlers.length >= 1, name);
    for (const [line, i] of handlers) {
      assert.equal(line, "on error errText number errNo", name);
      assert.equal(script[i + 1], "if errNo is -1743 then error errText number errNo", `${name}: -1743 ponownie rzucony`);
      assert.equal(script[i + 2], "end try", name);
    }
  }
});

test("list: rekordy jednego okna zbierane osobno i dopisywane w całości (bez częściowego okna); pola tylko od Terminala", () => {
  const s = SCRIPTS.list;
  const chunkReset = s.indexOf('set chunk to ""');
  const sameLength = s.indexOf("if (length of ttyList) is (length of pickedList) then");
  const append = s.indexOf("set listing to listing & chunk");
  const onError = s.indexOf("on error errText number errNo");
  assert.ok(chunkReset > 0 && chunkReset < sameLength && sameLength < append && append < onError, "zbierz → sprawdź długości → dopisz, wszystko w try");
  assert.equal(s.filter((l) => l.startsWith("set listing to")).length, 2, "jedno ustawienie początkowe i jedno dopisanie okna");
  assert.equal(s[s.length - 2], "return listing");
});

test("send przez lokalizator: notfound, changed (inne okno), sent — wynik skryptu mapowany 1:1, dane tylko w argv", async () => {
  const { calls, run } = recorder([ok("notfound"), ok("changed"), ok("sent"), ok("cokolwiek")]);
  const ta = new TerminalApp({ run });
  assert.equal(await ta.sendToTab("/dev/ttys010", "abc", "ekran", 7), "notfound");
  assert.equal(await ta.sendToTab("/dev/ttys010", "abc", "ekran", 7), "changed");
  assert.equal(await ta.sendToTab("/dev/ttys010", "abc", "ekran"), "sent");
  assert.equal(await ta.sendToTab("/dev/ttys010", "abc", "ekran"), "error", "nieznane wyjście skryptu");
  for (const c of calls) assert.deepEqual(split(c.args).script, [...SCRIPTS.send]);
  assert.deepEqual(calls.map((c) => split(c.args).argv[3]), ["7", "7", "", ""]);
});

test("skrypty kompilują się (osacompile, bez uruchamiania; tylko macOS z Terminal.app)", { skip: process.platform !== "darwin" || !existsSync("/usr/bin/osacompile") || !existsSync("/System/Applications/Utilities/Terminal.app") }, async () => {
  const dir = mkdtempSync(join(tmpdir(), "ta-osacompile-"));
  try {
    for (const [name, script] of Object.entries(SCRIPTS)) {
      const src = join(dir, `${name}.applescript`);
      writeFileSync(src, script.join("\n"));
      await new Promise<void>((resolve, reject) => execFile("/usr/bin/osacompile", ["-o", join(dir, `${name}.scpt`), src], { timeout: 20_000 },
        (e, _out, err) => (e ? reject(new Error(`${name}: ${String(err).trim()}`)) : resolve())));
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
