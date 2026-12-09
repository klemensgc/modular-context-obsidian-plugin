/** Wiedza Glauki o instalacji przez prawdziwą drogę: trasa `POST /api/commander/plan` (persona glauka) z peer guardem
 *  i atrapa binarki `claude`, która zapisuje argv i wejście każdego wywołania. Pytanie o połączenie agentów niesie kartę
 *  produktu i sekcję przewodnika; pytanie o pracę agentów niesie samą kartę (koszt rośnie najwyżej o nią), a wejście
 *  JSON jest w obu przypadkach bez dodatków. Prawdziwy claude nie startuje. */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "./commander";
import { startDockServer, type DockAgent } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { SETUP_CARD, SETUP_SECTIONS, setupTopicsFor } from "./glauka-setup";
import { glaukaRulesText, glaukaSystemPrompt } from "./glauka-prompt";
import { rmTemp } from "../testing/rm-temp";

const CID = "c_0123456789ab";
interface Call { argv: string[]; input: Record<string, any> }

function row(id: string, name: string): DockAgent {
  return { id, name, sessionId: "0d0c0000-0000-4000-8000-000000000003", glyphSvg: "", group: "done", kind: "interactive",
    detail: { kind: "done", text: "" }, meta: "", certainty: null, ageMs: 60_000, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: "test",
    verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, canPrompt: true, cwd: "/tmp" } as unknown as DockAgent;
}

async function rig(t: TestContext) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "mo-glauka-setup-")));
  const js = join(dir, "fake-claude.js");
  writeFileSync(js, [
    'const fs = require("node:fs"), path = require("node:path");',
    `const dir = ${JSON.stringify(dir)};`,
    'const argv = process.argv.slice(2);',
    'let stdin = ""; process.stdin.on("data", (d) => { stdin += d; });',
    'process.stdin.on("end", () => {',
    '  fs.appendFileSync(path.join(dir, "calls.jsonl"), JSON.stringify({ argv, input: JSON.parse(stdin) }) + "\\n");',
    '  const out = { say: "Open Set Up and click Connect.", intent: "chat", lang: "en", points: [], suggestions: [], refs: [], deliveries: [] };',
    '  process.stdout.write(JSON.stringify({ type: "result", is_error: false, structured_output: out, modelUsage: { "claude-sonnet-5-5": { outputTokens: 9 } } }));',
    '});',
  ].join("\n"));
  const bin = join(dir, "claude");
  writeFileSync(bin, `#!/bin/sh\nexec '${process.execPath}' '${js}' "$@"\n`);
  chmodSync(bin, 0o755);
  const agents = [row("p:0:3", "Landing")];
  const sent: string[] = [];
  const glauka = { readDay: async () => ({ entries: [], state: "empty" as const }), agentLog: async () => [], journalOn: () => true, journalDir: join(dir, "state", "journal") };
  const commander = new Commander({ bin, listAgents: () => agents, glauka,
    deliver: async (_id, _sid, prompt) => { sent.push(prompt); return { ok: true, message: "sent" }; } });
  const server = await startDockServer(0, { listAgents: () => agents, focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander },
  { peerGuard: PeerGuard.fixed("human") });
  t.after(() => { commander.close(); server.close(); rmTemp(dir); });
  const base = `http://127.0.0.1:${server.port}`;
  return {
    sent,
    ask: async (message: string) => {
      const res = await fetch(base + "/api/commander/plan", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
        body: JSON.stringify({ message, mode: "model", persona: "glauka", conversationId: CID, surface: "widget" }) });
      return { status: res.status, body: await res.json() as Record<string, any> };
    },
    calls: (): Call[] => existsSync(join(dir, "calls.jsonl")) ? readFileSync(join(dir, "calls.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)) : [],
  };
}

const flag = (argv: string[], name: string) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] : undefined; };

test("pytanie o połączenie agentów: karta i sekcja przewodnika w prompcie; pytanie o pracę: sama karta, wejście bez zmian", async (t) => {
  const r = await rig(t);
  const setup = await r.ask("how do I connect my agents");
  assert.equal(setup.status, 200, JSON.stringify(setup.body));
  const work = await r.ask("what did the agents finish today?");
  assert.equal(work.status, 200, JSON.stringify(work.body));
  const pl = await r.ask("jak podłączyć agentów do modularOS?");
  assert.equal(pl.status, 200, JSON.stringify(pl.body));
  const [c1, c2, c3] = r.calls();
  const p1 = flag(c1!.argv, "--system-prompt")!, p2 = flag(c2!.argv, "--system-prompt")!, p3 = flag(c3!.argv, "--system-prompt")!;
  // Pytanie o konfigurację: karta i sekcja „connect” (z poleceniem `/hooks` i kopią zapasową hooków).
  assert.ok(p1.includes(SETUP_CARD), "karta w prompcie pytania o konfigurację");
  assert.ok(p1.includes("MODULAROS GUIDE — "), "nagłówek przewodnika");
  assert.ok(p1.includes(SETUP_SECTIONS.connect), "sekcja o połączeniu agentów");
  assert.ok(p3.includes(SETUP_SECTIONS.connect), "to samo po polsku");
  // Pytanie o pracę agentów: karta jest, przewodnika nie ma, a bez karty zostają same reguły.
  assert.ok(p2.includes(SETUP_CARD), "karta zawsze w regułach");
  assert.ok(!p2.includes("MODULAROS GUIDE"), "bez przewodnika przy pytaniu o pracę");
  const rulesOnly = p2.replace(`\n${SETUP_CARD}`, "");
  assert.equal(p2.length - rulesOnly.length, SETUP_CARD.length + 1, "koszt pytania o pracę rośnie dokładnie o kartę");
  assert.ok(!rulesOnly.includes("MODULAROS"), "poza kartą nic o aplikacji");
  // Wejście JSON nie niesie przewodnika ani karty (wiedza leży w regułach, nie w danych).
  for (const c of [c1!, c2!]) assert.ok(!JSON.stringify(c.input).includes("MODULAROS"), "wejście bez karty");
  assert.deepEqual(Object.keys(c1!.input).sort(), Object.keys(c2!.input).sort(), "ten sam kształt wejścia");
  // Zasada Glauki z karty (bez zmian ustawień i poleceń) w złożonym prompcie obu języków, także przy pytaniu o pracę.
  for (const p of [p1, p2, p3]) assert.ok(p.includes(SETUP_RULE), "zasada karty w prompcie systemowym");
  // Nic nie poszło do agenta.
  assert.deepEqual(r.sent, []);
});

/** Pierwsza linia karty: Glauka nie zmienia ustawień i nie uruchamia poleceń; zmienia je Claude w Terminalu poleceniem
 *  `modularos`. Teksty wpisane tu, nie wzięte z karty, więc usunięcie albo zmiana zdania w karcie wywraca test. */
const SETUP_RULE = "You cannot change settings or run commands: say where the owner does it, put menu paths and commands in points, never setup steps in deliveries.";
const SETUP_COMMAND = "Claude in a Terminal session can change them with the modularos command.";

test("zasada karty: Glauka nie zmienia ustawień i nie uruchamia poleceń; zdanie w prompcie obu języków i w pliku reguł", () => {
  assert.ok(SETUP_CARD.split("\n")[0]!.endsWith(`${SETUP_RULE} ${SETUP_COMMAND}`), "pierwsza linia karty");
  for (const lang of ["en", "pl"] as const) {
    for (const s of [SETUP_RULE, SETUP_COMMAND]) {
      assert.ok(glaukaSystemPrompt(lang).includes(s), `prompt ${lang}`);
      assert.ok(glaukaSystemPrompt(lang, { setup: ["voice", "update"] }).includes(s), `prompt ${lang} z sekcjami`);
    }
  }
  assert.ok(glaukaRulesText().includes(SETUP_RULE), "plik reguł do wglądu");
});

test("wybór tematów: pytania o pracę agentów nie dostają przewodnika", () => {
  for (const m of ["what did Landing finish today?", "co zrobił Landing wczoraj?", "tell Landing to update the README", "who is waiting for me?", "is Docs still working?",
    "fix the settings page in Landing", "popraw ustawienia w Landingu", "add a setup step for Docs"]) {
    assert.deepEqual(setupTopicsFor(m), [], m);
  }
  // Słowo konfiguracji przy agencie wskazanym z listy (bez przyimka): też bez przewodnika.
  assert.deepEqual(setupTopicsFor("Landing: fix the settings page", { namesTarget: true }), []);
  // Obok słowa produktu albo bez wskazania agenta słowo konfiguracji dalej liczy się jako pytanie o aplikację.
  assert.deepEqual(setupTopicsFor("where are the modularOS settings?"), ["connect", "window"]);
  assert.deepEqual(setupTopicsFor("open the app settings in Landing"), ["connect", "window"]);
  assert.deepEqual(setupTopicsFor("how do I set up this?"), ["connect", "window"]);
  assert.deepEqual(setupTopicsFor("how do I turn on dictation?"), ["voice"]);
  assert.deepEqual(setupTopicsFor("how is modularOS configured?"), ["connect", "window"]);
  assert.ok(setupTopicsFor("where are the logs and how do I uninstall it?").includes("uninstall"));
  assert.ok(setupTopicsFor("jak zaktualizować modularOS?").includes("update"));
  // Nazwy z dzisiejszego menu i okien prowadzą do tych samych sekcji co dawne („Set Up”, „Health Check”).
  assert.deepEqual(setupTopicsFor("where is the Get started window?"), ["window"]);
  assert.deepEqual(setupTopicsFor("how do I see the first-launch again?"), ["window"]);
  assert.ok(setupTopicsFor("how do I repair modularOS?").includes("health"));
  assert.ok(setupTopicsFor("where do I report a problem?").includes("health"));
  assert.deepEqual(setupTopicsFor("where is the set up window?"), ["window"]);
  // Słowo „get started” przy agencie z listy nie jest pytaniem o aplikację.
  assert.deepEqual(setupTopicsFor("Landing: get started on the settings page", { namesTarget: true }), []);
});

test("karta i sekcje: Glauka nigdy nie każe otwierać linku zaproszenia (schemat modularos:// nie jest zarejestrowany)", () => {
  assert.ok(!/open (it|the link|the invite)\b[^.]*\bon\b/i.test(SETUP_CARD + Object.values(SETUP_SECTIONS).join("\n")));
  assert.ok(!/modularos:\/\//.test(SETUP_CARD + Object.values(SETUP_SECTIONS).join("\n")));
});
