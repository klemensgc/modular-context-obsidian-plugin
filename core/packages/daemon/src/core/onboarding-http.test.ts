/** Onboarding 2 przez HTTP: `POST /api/onboarding` za strażnikiem (agent = 403 agent-caller, nieustalony = 403 peer-unknown),
 *  `onboarding: 1` w /api/capabilities, droga status → preview → read → build → learned → seen → delete przez Commander
 *  i porównanie kształtu odpowiedzi ze złotymi plikami w testdata/onboarding/ (dekoduje je OnboardingStatusTests w aplikacji).
 *  Zmyślone sesje w /private/tmp/mo-onb-*, atrapa modelu ("dummy") — zero `claude -p`.
 *  MO_ONB_WRITE_GOLDEN=1 zapisuje złote pliki od nowa (z wyzerowanymi czasami). */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { generate } from "../../scripts/gen-galeria-sesje.mjs";
import { Commander } from "./commander";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { rmTemp } from "../testing/rm-temp";

const TMP = existsSync("/private/tmp") ? "/private/tmp" : "/tmp";
const GOLDEN = resolve(process.env.MC_DAEMON_ROOT ?? join(__dirname, "..", ".."), "src/core/testdata/onboarding");

async function setup(guard: PeerGuard = PeerGuard.fixed("human"), withGlauka = true) {
  const root = realpathSync(mkdtempSync(join(TMP, "mo-onb-http-")));
  const g = generate(root);
  const commander = new Commander({ bin: null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    planner: async () => ({ reply: "x", deliveries: [] }), galleryHome: g.home, promptSources: { claudeDir: g.claude, codexDir: g.codex }, glaukaVaultModel: "dummy",
    ...(withGlauka ? { glauka: { readDay: async () => ({ entries: [], state: "empty" as const }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } } : {}) } as never);
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: guard });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (body: unknown) => { const r = await fetch(base + "/api/onboarding", { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  const until = async (pred: (j: any) => boolean) => { for (let i = 0; i < 300; i++) { const r = await post({ op: "status" }); if (pred(r.j)) return r; await new Promise((x) => setTimeout(x, 20)); } throw new Error("timeout"); };
  return { root, g, base, post, until, learn: (commander as any).onboarding as { build(o: Record<string, unknown>): Promise<void> }, auto: join(root, "autopilot"), close: () => { commander.close(); server.close(); rmTemp(root); } };
}

/** Kształt: klucze i typy rekurencyjnie (tablice po pierwszym elemencie). */
function shape(v: unknown): unknown {
  if (Array.isArray(v)) return v.length ? [shape(v[0])] : [];
  if (v && typeof v === "object") return Object.fromEntries(Object.keys(v).sort().map((k) => [k, shape((v as Record<string, unknown>)[k])]));
  return v === null ? "null" : typeof v;
}
/** Złoty plik: czasy wyzerowane do stałej, ścieżki tmp zastąpione. */
function normalize(v: unknown, root: string): unknown {
  return JSON.parse(JSON.stringify(v, (k, x) => typeof x === "number" && /(At|^from$|^to$|^oldest$|^newest$)/.test(k) ? 1763424000000 : typeof x === "string" && x.startsWith(root) ? "/Users/test" + x.slice(root.length + 5) : x));
}
function golden(name: string, body: unknown, root: string) {
  const path = join(GOLDEN, name + ".json");
  const norm = normalize(body, root);
  if (process.env.MO_ONB_WRITE_GOLDEN === "1") { mkdirSync(GOLDEN, { recursive: true }); writeFileSync(path, JSON.stringify(norm, null, 2) + "\n"); return; }
  assert.ok(existsSync(path), `brak złotego pliku ${name}`);
  assert.deepEqual(shape(norm), shape(JSON.parse(readFileSync(path, "utf8"))), `kształt ${name} zgodny ze złotym plikiem`);
}

test("capabilities: onboarding = 1 przy folderze autopilota; bez Glauki brak pola i 501", async () => {
  const s = await setup();
  try { assert.equal((await (await fetch(s.base + "/api/capabilities")).json() as any).onboarding, 1); } finally { s.close(); }
  const n = await setup(PeerGuard.fixed("human"), false);
  try {
    assert.equal((await (await fetch(n.base + "/api/capabilities")).json() as any).onboarding, undefined);
    const r = await n.post({ op: "status" });
    assert.equal(r.status, 501); assert.equal(r.j.error, "onboarding-unavailable");
  } finally { n.close(); }
});

test("strażnik: agent = 403 agent-caller, nieustalony = 403 peer-unknown — każda operacja, nic nie powstaje na dysku", async () => {
  for (const [guard, err] of [[PeerGuard.fixed("agent"), "agent-caller"], [PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" } as never), "peer-unknown"]] as const) {
    const s = await setup(guard);
    try {
      for (const op of ["status", "learn-preview", "learn-read", "learn-build", "learn-stop", "learn-seen", "learn-delete"]) {
        const r = await s.post({ op });
        assert.equal(r.status, 403, op); assert.equal(r.j.error, err, op);
      }
      assert.ok(!existsSync(join(s.auto, "prompts"))); assert.ok(!existsSync(join(s.auto, "onboarding.json")));
    } finally { s.close(); }
  }
});

test("droga przez HTTP z kształtem złotych plików: idle → preview → read → learned → seen → delete", async () => {
  const s = await setup();
  try {
    const idle = await s.post({ op: "status" });
    assert.equal(idle.status, 200); assert.equal(idle.j.learn.phase, "idle"); assert.equal(idle.j.claude.available, true);
    assert.ok(!existsSync(join(s.auto, "prompts")));
    golden("status-idle", idle.j, s.root);
    const pv = await s.post({ op: "learn-preview" });
    assert.equal(pv.status, 200); assert.equal(pv.j.empty, false);
    golden("learn-preview", pv.j, s.root);
    const rd = await s.post({ op: "learn-read", excluded: [s.g.expected.privatePath] });
    assert.equal(rd.status, 200); assert.ok(["reading", "read"].includes(rd.j.learn.phase));
    const read = await s.until((j) => j.learn.phase === "read");
    golden("status-read", read.j, s.root);
    const moved = await s.post({ op: "learn-build", scope: "all" });
    assert.equal(moved.status, 410); assert.equal(moved.j.error, "moved", "trasa onboardingu nie uruchamia automatu");
    assert.equal((await s.post({ op: "status" })).j.learn.phase, "read", "nic nie ruszyło");
    await s.learn.build({ scope: "all" }); // budowa automatem (jak z Agent Gallery albo z wcześniejszej wersji)
    const learned = await s.until((j) => j.learn.phase === "learned");
    assert.ok(learned.j.learn.learned.notes.length <= 4);
    assert.equal(learned.j.glauka.used, false, "budowa vaultu to nie rozmowa z Glauką");
    assert.deepEqual(learned.j.advisors, { enabled: 4, total: 4 }, "czterej wbudowani, włączeni przy pierwszym zasiewie; Glauka nie liczy się jako doradca");
    golden("status-learned", learned.j, s.root);
    assert.equal((await s.post({ op: "learn-seen" })).j.learn.learned.seen, true);
    const del = await s.post({ op: "learn-delete" });
    assert.equal(del.j.learn.phase, "idle"); assert.equal(del.j.learn.consented, false);
    assert.equal((await s.post({ op: "bogus" })).status, 400);
  } finally { s.close(); }
});
