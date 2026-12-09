// Strażnik dróg do okna Ustawień w tekstach kodu (Swift w apps/macos/Sources, TypeScript usługi): po „Settings ›”,
// „Settings >” albo „Settings… >” w literale nie stoi wpisana z ręki nazwa strony. Drogę składa kod ze stałych: strony
// paska bocznego i nazwy dodatków (`AgentCopy.settingsPath` w aplikacji) albo strony i etykiety z listy operacji
// (`pagePath`, `rowPath`, `personRowPath` w agent-ops/render.ts), więc literał kończy się zaraz po znaku drogi
// („"Settings › " + …”, `${…}`, `\(…)`). Komentarze, testy i „System Settings” (ustawienia macOS) się nie liczą.
// Stare literały w plikach spoza paczki stoją na liście `KNOWN` z powodem; lista nie może mieć wpisów, które już nie
// trafiają.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { OPS, findOp } from "./ops";
import { pagePath, personRowPath, rowPath } from "./render";
import { M } from "../agent-cli/messages";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const repo = join(root, "../../..");

/** Wpisana z ręki droga: znak drogi po „Settings” i zaraz potem zwykły tekst (nie koniec literału, nie wstawka). */
const LITERAL = /(?<!System )\bSettings(?:…)? ?[›>] ?(?=[A-Za-z“"(])(?!"\s*\+)/g;

/** Literały spoza paczki (pliki bez zmian w tej paczce), do poprawy osobno: plik → fragment linii i powód. */
const KNOWN: ReadonlyArray<{ file: string; text: string; why: string }> = [
  { file: "apps/macos/Sources/MOCore/Agent/AgentCopy.swift", text: "Download it in Settings › Plugins › Voice", why: "TESTING.md cytuje to zdanie dosłownie (docs.test.ts), droga jest prawdziwa" },
  { file: "apps/macos/Sources/MOCore/Setup/SetupCopy.swift", text: "turned off in Settings › About", why: "zgoda w Get started, prawdziwa strona; plik poza paczką" },
  { file: "apps/macos/Sources/MOCore/Telemetry/TelemetryAbout.swift", text: "\"Settings › About\"", why: "przycisk informacji o raportach, prawdziwa strona; plik poza paczką" },
  { file: "apps/macos/Sources/MOCore/Hub/HubCopy.swift", text: "off in Settings › Plugins", why: "Get started, prawdziwa strona; plik poza paczką" },
  { file: "apps/macos/Sources/MOCore/Onboarding/ConnectFlow.swift", text: "in Settings › Agents.", why: "trzy zdania kroku Connect, prawdziwa strona; plik poza paczką" },
  { file: "apps/macos/Sources/MOCore/Updates/GitUpdate.swift", text: "Settings › Community plugins", why: "ustawienia Obsidiana, nie modularOS" },
  { file: "core/packages/daemon/src/telemetry-cli.ts", text: "(Settings › About)", why: "pomoc polecenia raportów, prawdziwa strona; plik poza paczką" },
  { file: "core/packages/daemon/src/core/agent-routes.ts", text: "Settings… > Agents > \\\"Let agents change modularOS\\\"", why: "zdanie odmowy usługi; polecenie drukuje własne (messages.ts); plik poza paczką" },
  { file: "core/packages/daemon/src/core/agent-routes.ts", text: "Settings… > Notch.", why: "zdanie odmowy usługi; polecenie drukuje własne (messages.ts); plik poza paczką" },
];

function files(dir: string, ext: string, acc: string[] = []): string[] {
  for (const n of readdirSync(dir)) {
    const p = join(dir, n);
    if (n === "node_modules" || n === "fixtures") continue;
    if (statSync(p).isDirectory()) { files(p, ext, acc); continue; }
    if (n.endsWith(ext) && !n.endsWith(".test.ts") && !n.endsWith(".generated.swift")) acc.push(p);
  }
  return acc;
}

/** Linie kodu bez komentarzy (`//` po spacji albo na początku, bloki `/* … *\/`, linie `*` dokumentacji). */
export function codeLines(text: string): { n: number; line: string }[] {
  const out: { n: number; line: string }[] = [];
  let block = false;
  text.split("\n").forEach((raw, i) => {
    let l = raw;
    if (block) {
      const e = l.indexOf("*/");
      if (e < 0) return;
      l = l.slice(e + 2);
      block = false;
    }
    const t = l.trim();
    if (t.startsWith("//") || t.startsWith("*")) return;
    const s = l.indexOf("/*");
    if (s >= 0 && !l.slice(0, s).match(/["'`][^"'`]*$/)) {
      const e = l.indexOf("*/", s + 2);
      if (e < 0) { block = true; l = l.slice(0, s); } else l = l.slice(0, s) + l.slice(e + 2);
    }
    l = l.replace(/(^|\s)\/\/\s.*$/, "$1");
    out.push({ n: i + 1, line: l });
  });
  return out;
}

export function literalPaths(text: string): string[] {
  const hits: string[] = [];
  for (const { line } of codeLines(text)) if (line.match(LITERAL)) hits.push(line.trim());
  return hits;
}

function scan(): { file: string; line: string }[] {
  const all = [
    ...files(join(repo, "apps/macos/Sources"), ".swift"),
    ...files(join(repo, "core/packages/daemon/src"), ".ts"),
  ];
  const out: { file: string; line: string }[] = [];
  for (const f of all) for (const line of literalPaths(readFileSync(f, "utf8"))) out.push({ file: relative(repo, f), line });
  return out;
}

test("strażnik: droga do Ustawień w tekście kodu jest składana ze stałych", () => {
  const hits = scan();
  const extra = hits.filter((h) => !KNOWN.some((k) => k.file === h.file && h.line.includes(k.text)));
  assert.deepEqual(extra, [], "literał drogi do Ustawień: złóż go ze stron paska bocznego albo z listy operacji");
  for (const k of KNOWN) {
    assert.ok(hits.some((h) => h.file === k.file && h.line.includes(k.text)), `KNOWN bez trafienia (usuń wpis): ${k.file} ${k.text}`);
  }
});

test("strażnik łapie wpisaną drogę, przepuszcza złożoną, komentarz i ustawienia macOS", () => {
  assert.equal(literalPaths(`let a = "Add a key in Settings › Voice"`).length, 1);
  assert.equal(literalPaths(`const a = "turn on Settings… > Agents."`).length, 1);
  assert.equal(literalPaths(`let a = "in Settings › " + SettingsPage.agents.title`).length, 0);
  assert.deepEqual(literalPaths("const a = `in ${pagePath(\"about\")}`"), []);
  assert.equal(literalPaths(`// Settings › Voice: komentarz`).length, 0);
  assert.equal(literalPaths(`  break  // Settings › Remote access: wykonawca`).length, 0);
  assert.equal(literalPaths(`/* Settings › Appearance */ let x = 1`).length, 0);
  assert.equal(literalPaths(`let t = "System Settings › Privacy & Security"`).length, 0);
});

test("drogi z listy: strona, wiersz z warunkiem i droga dla człowieka", () => {
  assert.equal(pagePath(OPS, "phone"), "Settings… > Plugins > Phone");
  assert.equal(rowPath(OPS, findOp("agents.terminal-app")!), 'Settings… > Agents > "Type into Terminal.app windows"');
  assert.equal(rowPath(OPS, findOp("voice.journal")!), 'Settings… > Plugins > Voice > "keep a work journal" (shown when the Voice plugin is on)');
  assert.equal(rowPath(OPS, findOp("superagent.chronicle")!), 'Superagent > "chronicle" (only modularos show superagent opens it)');
  assert.equal(personRowPath(OPS, findOp("voice.journal")!), 'Settings › Plugins › Voice › "keep a work journal"');
});

test("zdania polecenia: wiersz z warunkiem, a bez wiersza w oknie prawdziwa droga zamiast nieistniejącego miejsca", () => {
  const drum = findOp("glauka.drum")!;
  assert.equal(M.readOnly(OPS, drum).next, `there is no row for glauka.drum in the Settings window. ${drum.noRow}`);
  assert.equal(rowPath(OPS, findOp("plugins.other-macs")!), 'Settings… > Plugins > "Other Macs"');
  assert.equal(M.readOnly(OPS, findOp("remote.address")!).next,
    'the person changes it in Settings… > Plugins > Phone > "address" (shown when the Phone plugin is on and remote access is on).');
  assert.equal(M.refusal("switch-off").next, 'the person can turn it on in Settings… > Agents > "Let agents change modularOS".');
  assert.equal(M.refusal("old-app").next, "ask the person to update modularOS in Settings… > About.");
});
