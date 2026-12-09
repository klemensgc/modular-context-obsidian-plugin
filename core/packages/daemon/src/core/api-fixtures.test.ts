/** WP1-A5 (K0-16a): pliki wzorcowe `src/hooks/fixtures/api-*.json` — odpowiedzi `GET /api/health`,
 *  `/api/health?probe=1`, `/api/capabilities` i `/api/agents?monitor=1`, które czyta aplikacja (WP2-16,
 *  ekran „Stan”, tak jak WP2-06 czyta `install-*`/`status-*`). Pliki pisze ręcznie `scripts/api-fixtures.mjs`;
 *  ten test pilnuje, żeby nie zgniły:
 *  - uruchamia bundel testów (MC_DOCKD_BUNDLE z scripts/test.mjs) w piaskownicy przez `captureApiFixtures`
 *    z tego samego skryptu (ten sam generator, wolny port, tmp HOME/MC_DOCK_DIR, MC_DOCK_NOTIFY=0, atrapa
 *    `claude` ścieżką, bez sieci) i porównuje ZESTAW KLUCZY i TYPY wartości odpowiedzi z plikami — nie bajty;
 *    rozjazd → lista ścieżek i „odśwież: node scripts/api-fixtures.mjs”;
 *  - normalizacja zachowuje typy JSON i nie zostawia danych przebiegu;
 *  - pliki z dysku: bez ścieżek /Users/ i katalogów tymczasowych, bez pidów, portu i tokenów (stałe normalizacji),
 *    bez imienia właściciela i treści rutyn; tylko te cztery pliki `api-*`;
 *  - W12: `routines` w /api/health (także ?probe=1) i w /api/agents z tymi samymi liczbami;
 *  - K0-22d: `capabilities.commander.voice` i `transcriptionWav` obecne, /api/agents niesie te same zdolności;
 *  - przebieg: `MC_DOCK_OFFLINE=1` (K0-39a, WP1-A6) — zero żądań sieciowych (licznik no-net.cjs), `net.online` = null
 *    z `net.reason` = "offline-flag" w /api/agents i /api/health; atrapa `claude` bez `-p`, log demona bez `sync-spawn`
 *    i bez imienia. Bez bundla: skip. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { mkdtemp, readFile, readdir, rm } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const ROOT = process.env.MC_DAEMON_ROOT;
const skip = !BUNDLE || !existsSync(BUNDLE) || !ROOT ? "brak MC_DOCKD_BUNDLE albo MC_DAEMON_ROOT (uruchom przez npm run test)" : false;

type Doc = Record<string, any>;
interface Capture {
  docs: Record<string, Doc>;
  texts: Record<string, string>;
  raw: Record<string, Doc>;
  live: { pid: number; port: number; token: string };
  calls: string[];
  blocked: string[];
  log: string;
  exit: { code: number | null; signal: string | null } | null;
}
interface LeakCtx { boxes: string[]; nodes: string[]; pid: number; port: number; token: string }
interface ApiFixturesModule {
  API_FIXTURES: { name: string; path: string }[];
  FIXED: { pid: number; port: number };
  SANDBOX: { ownerName: string; claudeVersion: string; allowedClaudeCalls: string[]; routines: { title: string; template: string }[];
    proposal: { title: string; template: string } };
  REFRESH_HINT: string;
  captureApiFixtures(o: { bundle: string; base: string; timeoutMs?: number }): Promise<Capture>;
  leaks(text: string, ctx: LeakCtx): string[];
}

/** Kształt dokumentu: ścieżka → zbiór typów (`object`, `array`, `string`, `number`, `boolean`, `null`);
 *  elementy tablic pod `<ścieżka>[]`. Kolejność kluczy nie ma znaczenia. */
function shapeOf(v: unknown, path = "", out = new Map<string, Set<string>>()): Map<string, Set<string>> {
  const t = v === null ? "null" : Array.isArray(v) ? "array" : typeof v;
  let set = out.get(path);
  if (!set) out.set(path, (set = new Set()));
  set.add(t);
  if (Array.isArray(v)) for (const x of v) shapeOf(x, `${path}[]`, out);
  else if (v && typeof v === "object") for (const [k, x] of Object.entries(v)) shapeOf(x, path ? `${path}.${k}` : k, out);
  return out;
}

const types = (s: Set<string>) => [...s].sort().join("|");

/** Różnice kształtu `live` względem `file` (pusta lista = zgodne). */
function shapeDiff(file: unknown, live: unknown): string[] {
  const a = shapeOf(file);
  const b = shapeOf(live);
  const out: string[] = [];
  for (const [p, t] of b) if (!a.has(p)) out.push(`+ ${p || "(korzeń)"}: ${types(t)} — nowe w odpowiedzi demona`);
  for (const [p, t] of a) {
    const l = b.get(p);
    if (!l) out.push(`- ${p || "(korzeń)"}: ${types(t)} — brak w odpowiedzi demona`);
    else if (types(t) !== types(l)) out.push(`~ ${p || "(korzeń)"}: w pliku ${types(t)}, w odpowiedzi ${types(l)}`);
  }
  return out;
}

/** Wartości pól o danej nazwie (na każdej głębokości; także obiekty, np. `probe.port`). */
function fieldValues(v: unknown, name: string, out: unknown[] = []): unknown[] {
  if (Array.isArray(v)) for (const x of v) fieldValues(x, name, out);
  else if (v && typeof v === "object") for (const [k, x] of Object.entries(v)) { if (k === name) out.push(x); fieldValues(x, name, out); }
  return out;
}

/** W12: liczby rutyn w /api/health i /api/health?probe=1 = znacznik w /api/agents. */
function assertW12(health: Doc, probe: Doc, agents: Doc, what: string) {
  const h = health.routines;
  const a = agents.routines;
  assert.ok(h && a, `${what}: routines w /api/health i /api/agents`);
  assert.equal(h.due, a.due.length, `${what}: health.routines.due = liczba slotów w agents.routines.due`);
  assert.equal(h.open, a.open, `${what}: open`);
  assert.equal(h.enabled, a.enabled, `${what}: enabled`);
  assert.deepEqual(probe.routines, h, `${what}: ?probe=1 niesie te same routines co /api/health`);
}

/** Piaskownica w katalogu tymczasowym jak inne testy integracyjne; gniazdo `<dir>/.modular-context/dock/host.sock`
 *  musi się zmieścić w `sun_path` (103 B) — przy długim TMPDIR krótka ścieżka K0-40b. */
async function sandboxBase(): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "a5-"));
  if (Buffer.byteLength(join(dir, ".modular-context/dock/host.sock")) <= 103) return dir;
  await rm(dir, { recursive: true, force: true });
  return `/private/tmp/mo-A5-${process.pid}`;
}

test("pliki wzorcowe api-*.json (WP1-A5, K0-16a): kształt = odpowiedź demona, W12, K0-22d, bez danych przebiegu", { skip, timeout: 90_000 }, async (t) => {
  const mod = (await import(pathToFileURL(join(ROOT!, "scripts/api-fixtures.mjs")).href)) as ApiFixturesModule;
  const dir = join(ROOT!, "src/hooks/fixtures");
  const refresh = mod.REFRESH_HINT;
  const names = mod.API_FIXTURES.map((f) => f.name);
  const cap = await mod.captureApiFixtures({ bundle: BUNDLE!, base: await sandboxBase() });

  const disk: Record<string, Doc> = {};
  const diskText: Record<string, string> = {};
  await t.test("cztery pliki api-* istnieją, bez osieroconych, w formacie generatora", async () => {
    const present = (await readdir(dir)).filter((f) => /^api-.*\.json$/.test(f)).map((f) => f.slice(0, -5)).sort();
    for (const n of names) assert.ok(present.includes(n), `brak pliku wzorcowego ${n}.json — ${refresh}`);
    assert.deepEqual(present, [...names].sort(), `w fixtures/ tylko pliki api-* z listy (bez osieroconych) — ${refresh}`);
    for (const n of names) {
      diskText[n] = await readFile(join(dir, `${n}.json`), "utf8");
      try { disk[n] = JSON.parse(diskText[n]); }
      catch { return assert.fail(`${n}.json nie jest JSON-em — ${refresh}`); }
      assert.equal(diskText[n], JSON.stringify(disk[n], null, 2) + "\n", `${n}.json: format generatora (wcięcie 2, \\n na końcu) — ${refresh}`);
    }
  });
  if (Object.keys(disk).length !== names.length) return;

  await t.test("zestaw kluczy i typy wartości = odpowiedź demona (nie bajty)", () => {
    const problems: string[] = [];
    for (const n of names) for (const d of shapeDiff(disk[n], cap.raw[n])) problems.push(`${n}.json ${d}`);
    if (problems.length) assert.fail(`pliki wzorcowe rozjechały się z odpowiedziami demona — ${refresh}\n  ${problems.join("\n  ")}`);
  });

  await t.test("normalizacja zachowuje typy JSON i nie zostawia danych przebiegu", () => {
    for (const n of names) {
      assert.deepEqual(shapeDiff(cap.raw[n], cap.docs[n]), [], `${n}: normalizacja zmienia kształt`);
      assert.equal(cap.texts[n], JSON.stringify(cap.docs[n], null, 2) + "\n");
    }
    const health = cap.raw["api-health"];
    assert.equal(health.daemon.pid, cap.live.pid, "surowe health.daemon.pid = pid procesu demona");
    assert.equal(cap.raw["api-health-probe"].probe.port.port, cap.live.port);
    assert.equal(cap.docs["api-health"].daemon.pid, mod.FIXED.pid);
  });

  await t.test("pliki z dysku: bez /Users/, katalogów tymczasowych, pidów, portu, tokenów, imienia i treści rutyn", () => {
    const ctx: LeakCtx = { boxes: [], nodes: [process.execPath], pid: cap.live.pid, port: cap.live.port, token: cap.live.token };
    for (const n of names) {
      assert.deepEqual(mod.leaks(diskText[n], ctx), [], `${n}.json — ${refresh}`);
      for (const s of ["/Users/", "/private/", "/var/folders/", homedir()]) assert.ok(!diskText[n].includes(s), `${n}.json zawiera ${s}`);
      const nums = (name: string) => fieldValues(disk[n], name).filter((x) => typeof x === "number");
      for (const pid of nums("pid")) assert.equal(pid, mod.FIXED.pid, `${n}.json: pid = stała normalizacji`);
      for (const port of nums("port")) assert.equal(port, mod.FIXED.port, `${n}.json: port = stała normalizacji`);
      for (const id of [...fieldValues(disk[n], "serverInstanceId"), ...fieldValues(disk[n], "instanceId")]) {
        assert.match(String(id), /^<\w+>$/, `${n}.json: identyfikator instancji zastąpiony`);
      }
      for (const p of fieldValues(disk[n], "path")) if (typeof p === "string") assert.match(p, /^\/HOME\//, `${n}.json: ścieżka ${p} poza /HOME`);
    }
    assert.ok(!diskText["api-health"].includes(cap.live.token), "token host.token");
  });

  await t.test("W12: routines w /api/health, ?probe=1 i /api/agents — te same liczby", () => {
    assertW12(disk["api-health"], disk["api-health-probe"], disk["api-agents"], "pliki");
    assertW12(cap.raw["api-health"], cap.raw["api-health-probe"], cap.raw["api-agents"], "demon");
    // Piaskownica: 3 rutyny (jedna z zaległym przypomnieniem dziennym), 1 propozycja — liczby nie są zerami.
    assert.deepEqual([disk["api-health"].routines.routines, disk["api-health"].routines.open, disk["api-health"].routines.due], [3, 1, 1]);
    assert.deepEqual([cap.raw["api-health"].routines.routines, cap.raw["api-health"].routines.open, cap.raw["api-health"].routines.due], [3, 1, 1]);
    assert.deepEqual(Object.keys(disk["api-health"].routines).sort(), ["detector", "due", "enabled", "history", "open", "routines", "saveErrors", "skipped"]);
    assert.deepEqual(disk["api-capabilities"].routines, { available: true, version: 1, import: false });
  });

  await t.test("K0-22d: capabilities.commander.voice i transcriptionWav; /api/agents niesie te same zdolności", () => {
    for (const [what, caps, agents] of [["pliki", disk["api-capabilities"], disk["api-agents"]], ["demon", cap.raw["api-capabilities"], cap.raw["api-agents"]]] as const) {
      const c = caps.commander;
      assert.ok(c && typeof c === "object", `${what}: capabilities.commander`);
      assert.deepEqual(Object.keys(c.voice ?? {}).sort(), ["backend", "language"], `${what}: commander.voice`);
      assert.equal(typeof c.transcriptionWav, "boolean", `${what}: commander.transcriptionWav`);
      assert.deepEqual(agents.commander, c, `${what}: /api/agents.commander = /api/capabilities.commander`);
    }
    // Atrapa whisper-cli + model pod HOME, voice.backend auto, bez ffmpeg.
    assert.deepEqual(cap.raw["api-capabilities"].commander.voice, { backend: "auto", language: "pl" });
    assert.equal(cap.raw["api-capabilities"].commander.transcriptionWav, true);
    assert.equal(cap.raw["api-capabilities"].commander.transcription, false);
  });

  await t.test("przebieg w piaskownicy: bez sieci, atrapa claude bez -p, log bez sync-spawn i imienia", () => {
    assert.deepEqual(cap.blocked, [], "MC_DOCK_OFFLINE=1: zero żądań do hostów spoza pętli zwrotnej (licznik no-net.cjs)");
    const net = cap.raw["api-agents"].net;
    assert.equal(net.online, null, "offline-flag: stan nieznany, nie fałszywe offline");
    assert.equal(net.reason, "offline-flag");
    assert.equal(net.checkedAt, 0, "nic nie sprawdzano");
    const { stalled: _stalled, ...health } = net;
    assert.deepEqual(cap.raw["api-health"].net, health, "/api/health.net = /api/agents.net bez stalled");
    assert.deepEqual(cap.raw["api-health-probe"].net, health, "?probe=1 niesie ten sam net");
    assert.ok(cap.calls.includes("--version"), "sonda wersji przez atrapę");
    assert.deepEqual(cap.calls.filter((c) => !mod.SANDBOX.allowedClaudeCalls.includes(c)), [], "żadnych innych wywołań claude (bez -p)");
    assert.doesNotMatch(cap.log, /sync-spawn/);
    assert.ok(!cap.log.includes(mod.SANDBOX.ownerName), "imię nie trafia do dockd.log");
    assert.equal(cap.exit?.code, 0, "demon kończy SIGTERM kodem 0");
  });
});
