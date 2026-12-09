/** Rozmowa z Glauką w widżecie: prompt dla agenta z odpowiedzi planu staje się kartą szkicu (ta sama karta, co Look
 *  i „Draft this with Glauka”), a wysyła go wyłącznie gest na tej karcie (`/api/glauka/draft/send`). Słowa „do it” w rozmowie
 *  odświeżają szkic i niczego nie wysyłają. Strona modułu bez zmian. Prawdziwe trasy HTTP w procesie (port 0), atrapy planera
 *  i `deliver`, dziennik w tmp (mo-glauka-rozmowa-*), zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "./commander";
import { startDockServer, type DockAgent, type DockServerHooks } from "./dock-server";
import type { GlaukaPlannerInput } from "./glauka-context";
import { PeerGuard } from "./peer-guard";
import { dropSendPromises, isSendPromise } from "./glauka-policy";
import { rmTemp } from "../testing/rm-temp";

const CID = "c_0123456789ab";
const PROMPT = "Fix the VAT rounding in src/totals.ts, then run npm test.";

function demoRow(id: string, name: string, extra: Partial<DockAgent> = {}): DockAgent {
  return { id, name, sessionId: `0d0c0000-0000-4000-8000-${id.replace(/\D/g, "").padStart(12, "0")}`, glyphSvg: "", group: "done", kind: "interactive",
    detail: { kind: "done", text: "" }, meta: "", certainty: null, ageMs: 60_000, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: "test",
    verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, canPrompt: true, ...extra } as DockAgent;
}

/** Odpowiedź modelu z obietnicą przycisku: prompt w `deliveries`, zdanie obiecujące przycisk, sugestie `send` i `open`. */
function modelSays(prompt = PROMPT): unknown {
  return { say: "Here is a prompt for Invoices. Confirm to send it.", intent: "command", lang: "en", points: [], refs: ["p:0:3"],
    suggestions: [{ kind: "send", delivery: 0 }, { kind: "open", agentId: "p:0:3" }], deliveries: [{ agentId: "p:0:3", prompt }] };
}

async function setup() {
  const root = mkdtempSync(join(tmpdir(), "mo-glauka-rozmowa-"));
  const rows = [demoRow("p:0:2", "Docs"), demoRow("p:0:3", "Invoices")];
  const inputs: GlaukaPlannerInput[] = [];
  const delivered: string[] = [];
  let reply: () => unknown = () => modelSays();
  let gate: Promise<void> = Promise.resolve();
  let drafterGate: Promise<void> = Promise.resolve();
  let plannerGate: Promise<void> = Promise.resolve();
  const commander = new Commander({ bin: null, listAgents: () => rows,
    deliver: async (id) => { await gate; delivered.push(id); return { ok: true, message: "synthetic" }; },
    glaukaPlanner: async (input) => { inputs.push(input); await plannerGate; return reply(); },
    glaukaDrafter: async (req: any) => { await drafterGate; return { say: "Docs gets the date task.", prompt: req.input?.previous ? "Print the date in UTC in folder a." : "Print the date in folder a.", to: "p:0:2", lang: "en" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } });
  const hooks: DockServerHooks = { listAgents: () => rows, focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (path: string, body: unknown) => { const r = await fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  const ask = (message: string, surface: "widget" | "module" = "widget") =>
    post("/api/commander/plan", { persona: "glauka", mode: "model", message, conversationId: CID, surface });
  return { rows, inputs, delivered, post, ask, setReply: (f: () => unknown) => { reply = f; }, setGate: (g: Promise<void>) => { gate = g; },
    setDrafterGate: (g: Promise<void>) => { drafterGate = g; },
    setPlannerGate: (g: Promise<void>) => { plannerGate = g; }, base, headers,
    askIn: (conversationId: string, message: string) => post("/api/commander/plan", { persona: "glauka", mode: "model", message, conversationId, surface: "widget" }),
    close: () => { commander.close(); server.close(); rmTemp(root); } };
}

test("widżet: prompt z rozmowy = karta szkicu; bez sugestii send i bez planu do wysłania; „do it” odświeża szkic; wysyła tylko karta", async () => {
  const s = await setup();
  try {
    const a = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    assert.equal(a.status, 200);
    const g = a.j.plan.glauka;
    assert.equal(g.draft.prompt, PROMPT);
    assert.deepEqual([g.draft.to.agentId, g.draft.to.reason, g.draft.origin, g.draft.rev, g.draft.fromReply], ["p:0:3", "named", "talk", 1, true]);
    assert.deepEqual(g.suggestions.map((x: any) => x.kind), ["open"], "rozmowa bez sugestii send");
    assert.equal(g.say, "Here is a prompt for Invoices.", "zdanie-polecenie o potwierdzeniu wypada");
    assert.equal(s.inputs[0].surface, "widget", "model wie, że prompt stanie jako karta pod wcięciem");
    // Plan rozmowy nie jest drugą drogą wysyłki.
    assert.equal((await s.post("/api/commander/send", { planId: a.j.plan.id })).status, 409);
    assert.deepEqual(s.delivered, []);
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft.id, g.draft.id, "ten sam szkic co na karcie");
    // „do it, and add a zero rate test” w rozmowie: model dostaje wątek i zwraca polecenie ze zmianą → nowa wersja tego
    // samego szkicu (Undo wraca do pierwszej), nic nie wychodzi.
    s.setReply(() => modelSays(PROMPT + " Add a test for a zero VAT rate."));
    const b = await s.ask("do it, and add a zero rate test");
    assert.equal(b.status, 200);
    assert.equal(s.inputs[1].thread?.length, 1, "druga wiadomość z wątkiem");
    const d2 = b.j.plan.glauka.draft;
    assert.deepEqual([d2.id, d2.rev, d2.to.reason], [g.draft.id, 2, "named"]);
    assert.deepEqual(b.j.plan.glauka.suggestions.map((x: any) => x.kind), ["open"]);
    assert.deepEqual(s.delivered, [], "słowa w rozmowie niczego nie wysyłają");
    assert.equal((await s.post("/api/glauka/draft/send", { draftId: g.draft.id, rev: 1 })).status, 409, "wersja sprzed zmiany już nie wychodzi");
    // Gest na karcie: jedyna wysyłka.
    const sent = await s.post("/api/glauka/draft/send", { draftId: d2.id, rev: 2 });
    assert.deepEqual(sent, { status: 200, j: { ok: true, outcome: "sent", text: "Sent to Invoices." } });
    assert.deepEqual(s.delivered, ["p:0:3"]);
  } finally { s.close(); }
});

test("widżet: odpowiedź bez promptu zostaje bez zmian, każde zdanie (PL)", async () => {
  const s = await setup();
  try {
    s.setReply(() => ({ say: "Docs potwierdził, że testy przechodzą. Kliknij Wyślij w terminalu Docs, gdy skończy.", intent: "agent", lang: "pl", points: [], refs: ["p:0:2"], suggestions: [{ kind: "open", agentId: "p:0:2" }], deliveries: [] }));
    const a = await s.ask("Co z testami w Docs?");
    assert.equal(a.status, 200);
    assert.equal(a.j.plan.glauka.draft, undefined);
    assert.equal(a.j.plan.glauka.say, "Docs potwierdził, że testy przechodzą. Kliknij Wyślij w terminalu Docs, gdy skończy.", "bez promptu bezpiecznik nie tnie");
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft, null);
  } finally { s.close(); }
});

test("widżet: odpowiedź z promptem gubi tylko zdanie-polecenie do człowieka, opis zostaje; adresat wybrany przez Glaukę nie jest „named”", async () => {
  const s = await setup();
  try {
    s.setReply(() => ({ say: "Docs potwierdził zmianę wczoraj. Kliknij Wyślij.", intent: "command", lang: "pl", points: [], refs: ["p:0:3"],
      suggestions: [{ kind: "send", delivery: 0 }], deliveries: [{ agentId: "p:0:3", prompt: PROMPT }] }));
    const a = await s.ask("Napisz prompt do niego o zaokrągleniu VAT");
    assert.equal(a.status, 200);
    assert.equal(a.j.plan.glauka.say, "Docs potwierdził zmianę wczoraj.");
    assert.deepEqual([a.j.plan.glauka.draft.to.reason, a.j.plan.glauka.draft.to.reasonText], ["talk", "Glauka picked it from the conversation."]);
  } finally { s.close(); }
});

test("widżet: rozmowa nie zmienia widocznego szkicu innego agenta — jej szkic czeka w kolejce; ten sam agent dostaje nową wersję w swojej pozycji; poprawka w toku zostaje", async () => {
  const s = await setup();
  try {
    // Szkic spoza rozmowy (droga szkicu: „Tell Docs to…”) stoi pod wcięciem.
    const own = await s.post("/api/glauka/draft", { message: "Tell Docs to print the date" });
    assert.equal(own.status, 200);
    assert.equal(own.j.draft.fromReply, undefined, "szkic spoza rozmowy bierze klawiaturę jak dotąd");
    const a = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    assert.equal(a.status, 200);
    assert.equal(a.j.plan.glauka.draft, undefined);
    assert.equal(a.j.plan.glauka.say, "A draft for Docs is under the notch. The draft for Invoices waits in line and comes up after it.");
    const waitingId = a.j.plan.glauka.heldPrompt.draftId;
    assert.match(waitingId, /^d_[0-9a-f]{12}$/);
    const visible = (await s.post("/api/glauka/draft/get", {})).j.draft;
    assert.deepEqual([visible.id, visible.rev, visible.waiting], [own.j.draft.id, 1, 1], "szkic nietknięty, za nim czeka jeden");
    // Poprawka w toku (model szkicu pracuje): rozmowa czeka, poprawka dochodzi do końca.
    let open!: () => void;
    s.setDrafterGate(new Promise<void>((r) => { open = r; }));
    const revising = s.post("/api/glauka/draft", { draftId: own.j.draft.id, message: "in UTC" });
    await new Promise((r) => setTimeout(r, 30));
    const b = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    assert.equal(b.status, 409, "rozmowa czeka, aż poprawka skończy");
    open();
    const rev = await revising;
    assert.deepEqual([rev.status, rev.j.draft.id, rev.j.draft.rev, rev.j.draft.prompt], [200, own.j.draft.id, 2, "Print the date in UTC in folder a."]);
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft.rev, 2, "poprawka nie zginęła");
    const closed = (await s.post("/api/glauka/draft/close", { draftId: own.j.draft.id, why: "discard" })).j;
    assert.deepEqual([closed.ok, closed.next.id, closed.next.prompt, closed.next.to.agentId], [true, waitingId, PROMPT, "p:0:3"], "po odrzuceniu następny z kolejki");

    // Szkic z rozmowy odłożony (esc przy pustej kolejce): następna odpowiedź tej rozmowy daje mu nową wersję w miejscu.
    const talkId = waitingId;
    assert.deepEqual((await s.post("/api/glauka/draft/close", { draftId: talkId, why: "esc" })).j, { ok: true });
    s.setReply(() => modelSays("Add a test for a zero VAT rate."));
    const c2 = await s.ask("and a zero rate test");
    assert.deepEqual([c2.j.plan.glauka.draft.id, c2.j.plan.glauka.draft.rev], [talkId, 2]);
    const held = (await s.post("/api/glauka/draft/get", {})).j.draft;
    assert.deepEqual([held.id, held.rev, held.prompt], [talkId, 2, "Add a test for a zero VAT rate."]);
    // Odpowiedź z innej rozmowy dla tego samego agenta: ta sama pozycja, nie druga.
    s.setReply(() => modelSays("Add a test for a zero VAT rate in src/totals.test.ts."));
    const other = await s.askIn("c_ba9876543210", "Write a prompt for Invoices to add a zero VAT test");
    assert.deepEqual([other.j.plan.glauka.draft.id, other.j.plan.glauka.draft.rev], [talkId, 3]);
    // Szkic przepięty na Docs, odpowiedź dla Invoices: czeka w kolejce za szkicem dla Docs.
    assert.equal((await s.post("/api/glauka/draft/target", { draftId: talkId, agentId: "p:0:2" })).status, 200);
    const c3 = await s.ask("and a zero rate test");
    assert.equal(c3.j.plan.glauka.draft, undefined);
    assert.match(c3.j.plan.glauka.say, /^A draft for Docs is under the notch\./);
    const still = (await s.post("/api/glauka/draft/get", {})).j.draft;
    assert.deepEqual([still.id, still.rev, still.to.agentId, still.waiting], [talkId, 3, "p:0:2", 1]);
    assert.deepEqual(s.delivered, []);
  } finally { s.close(); }
});

test("widżet: poprzedni szkic właśnie się wysyła — nowy nie powstaje, zdanie mówi to wprost, nic do wysłania z rozmowy", async () => {
  const s = await setup();
  try {
    const a = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    let open!: () => void;
    s.setGate(new Promise<void>((r) => { open = r; }));
    const sending = s.post("/api/glauka/draft/send", { draftId: a.j.plan.glauka.draft.id, rev: 1 });
    await new Promise((r) => setTimeout(r, 30));
    s.setReply(() => modelSays("Add a test for a zero VAT rate."));
    const b = await s.ask("Also ask for a zero VAT test");
    assert.equal(b.status, 200);
    assert.equal(b.j.plan.glauka.draft, undefined);
    assert.equal(b.j.plan.glauka.say, "I couldn't open a draft for Invoices right now. Ask me again in a moment.");
    assert.ok(!b.j.plan.glauka.suggestions.some((x: any) => x.kind === "send"));
    assert.equal((await s.post("/api/commander/send", { planId: b.j.plan.id })).status, 409);
    open();
    assert.equal((await sending).j.outcome, "sent");
    assert.deepEqual(s.delivered, ["p:0:3"], "wyszedł tylko szkic z karty");
  } finally { s.close(); }
});

test("strona modułu bez zmian: sugestia send i wysyłka planu jak dotąd, bez szkicu", async () => {
  const s = await setup();
  try {
    const a = await s.ask("Tell Invoices to fix the VAT rounding", "module");
    assert.equal(a.status, 200);
    assert.equal(a.j.plan.glauka.draft, undefined);
    assert.ok(a.j.plan.glauka.suggestions.some((x: any) => x.kind === "send"));
    const sent = await s.post("/api/commander/send", { planId: a.j.plan.id });
    assert.equal(sent.status, 200);
    assert.deepEqual(s.delivered, ["p:0:3"]);
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft, null);
  } finally { s.close(); }
});

test("bezpiecznik zdań: znikają tylko polecenia do człowieka obiecujące przycisk wysyłki (PL/EN)", () => {
  const stays = ["Docs potwierdził zmianę.", "zatwierdzone wczoraj", "The agent confirmed the fix.", "Testy potwierdzają poprawkę.",
    "Docs zatwierdził plan.", "Potwierdzam, że testy przechodzą.", "Docs will confirm the numbers.", "You confirmed it yesterday.",
    "The draft for Docs is under the notch.", "Click-through rate went up.", "Szkic dla Docs jest pod wcięciem.",
    "Kliknij Open, żeby zobaczyć log.", "Docs wysłał potwierdzenie.", "Docs potwierdził wysyłkę.", "Zatwierdzone, wysyłka poszła.",
    "Kliknij Open, żeby zobaczyć, co wysłał.", "Click Open to see what it sent."];
  const goes = ["Confirm to send it.", "Tap send to deliver it", "Kliknij Wyślij", "Kliknij Wyślij.", "Potwierdź, a wyślę.", "Zatwierdz i wysyłam.",
    "Naciśnij Send pod wcięciem.", "Just press Send.", "Once you confirm, I'll send it.", "You can tap the send button.", "\"Click Send\" to go."];
  for (const x of stays) assert.equal(isSendPromise(x), false, x);
  for (const x of goes) assert.equal(isSendPromise(x), true, x);
  assert.equal(dropSendPromises("Here is a prompt for Invoices. Confirm to send it."), "Here is a prompt for Invoices.");
  assert.equal(dropSendPromises("Docs potwierdził zmianę. Kliknij Wyślij, a pójdzie."), "Docs potwierdził zmianę.");
});

test("widżet: klient zerwał pytanie, zanim usługa przyjęła szkic — szkic nie powstaje", async () => {
  const s = await setup();
  try {
    let open!: () => void;
    s.setPlannerGate(new Promise<void>((r) => { open = r; }));
    const ac = new AbortController();
    const gone = fetch(s.base + "/api/commander/plan", { method: "POST", headers: s.headers, signal: ac.signal,
      body: JSON.stringify({ persona: "glauka", mode: "model", message: "Write a prompt for Invoices to fix the VAT rounding", conversationId: CID, surface: "widget" }) })
      .then(() => "answered", () => "aborted");
    for (let i = 0; i < 200 && s.inputs.length === 0; i++) await new Promise((r) => setTimeout(r, 10));
    assert.equal(s.inputs.length, 1, "planer dostał pytanie");
    ac.abort();
    assert.equal(await gone, "aborted");
    await new Promise((r) => setTimeout(r, 30));
    open();
    // Następne pytanie przechodzi dopiero po zakończeniu zerwanego (409 = poprzednie jeszcze trwa).
    s.setPlannerGate(Promise.resolve());
    let next = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    for (let i = 0; i < 100 && next.status === 409; i++) { await new Promise((r) => setTimeout(r, 10)); next = await s.ask("Write a prompt for Invoices to fix the VAT rounding"); }
    assert.equal(next.status, 200);
    assert.equal(next.j.plan.glauka.draft.rev, 1, "zerwane pytanie nie zostawiło szkicu, który teraz dostałby drugą wersję");
    assert.equal(s.inputs[1].thread?.length ?? 0, 0, "zerwane pytanie nie weszło do wątku");
    assert.deepEqual((await s.post("/api/glauka/draft/close", { draftId: next.j.plan.glauka.draft.id, why: "discard" })).j, { ok: true });
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft, null);
    assert.deepEqual(s.delivered, []);
  } finally { s.close(); }
});

test("widżet: zamknięcie ze starym draftId nie zamyka nowszego szkicu", async () => {
  const s = await setup();
  try {
    const a = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    const old = a.j.plan.glauka.draft.id;
    assert.deepEqual((await s.post("/api/glauka/draft/close", { draftId: old, why: "discard" })).j, { ok: true });
    const b = await s.post("/api/glauka/draft", { message: "Tell Docs to print the date" });
    assert.equal(b.status, 200);
    assert.notEqual(b.j.draft.id, old);
    // Aplikacja pominęła odpowiedź z pierwszym szkicem i zamyka go po fakcie: usługa nie rusza bieżącego.
    for (const why of ["discard", "esc", "copied"]) {
      assert.equal((await s.post("/api/glauka/draft/close", { draftId: old, why })).status, 410, why);
    }
    const cur = (await s.post("/api/glauka/draft/get", {})).j.draft;
    assert.deepEqual([cur.id, cur.prompt], [b.j.draft.id, "Print the date in folder a."]);
    assert.equal((await s.post("/api/glauka/draft/send", { draftId: b.j.draft.id, rev: 1 })).j.outcome, "sent", "szkic nie został odłożony");
  } finally { s.close(); }
});

test("widżet: pod wcięciem czeka inny szkic — prompt zostaje w odpowiedzi jako tekst, bez wysyłki", async () => {
  const s = await setup();
  try {
    const own = await s.post("/api/glauka/draft", { message: "Tell Docs to print the date" });
    const a = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    assert.equal(a.status, 200);
    const g = a.j.plan.glauka;
    assert.equal(g.draft, undefined);
    const { draftId, ...held } = g.heldPrompt;
    assert.deepEqual(held, { agentId: "p:0:3", agentName: "Invoices", prompt: PROMPT, behind: "Docs", rev: 1, waiting: 1 });
    assert.match(draftId, /^d_[0-9a-f]{12}$/, "prompt czeka w kolejce szkiców");
    assert.ok(!g.suggestions.some((x: any) => x.kind === "send"), "bez sugestii send");
    assert.equal((await s.post("/api/commander/send", { planId: a.j.plan.id })).status, 409, "plan nie jest drogą wysyłki");
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft.id, own.j.draft.id, "szkic pod wcięciem nietknięty");
    // Zwykła odpowiedź i szkic z rozmowy nie niosą tego pola.
    assert.equal((await s.post("/api/glauka/draft/close", { draftId: own.j.draft.id, why: "discard" })).j.next.id, draftId);
    const b = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    assert.equal(b.j.plan.glauka.heldPrompt, undefined);
    assert.equal(b.j.plan.glauka.draft.prompt, PROMPT);
    assert.deepEqual(s.delivered, []);
  } finally { s.close(); }
});

test("widżet: po wysłaniu widocznego staje następny z kolejki, a Send ze starej karty (także podwójny klik) nie trafia do nikogo innego", async () => {
  const s = await setup();
  try {
    const own = await s.post("/api/glauka/draft", { message: "Tell Docs to print the date" });
    const a = await s.ask("Write a prompt for Invoices to fix the VAT rounding");
    const waitingId = a.j.plan.glauka.heldPrompt.draftId;
    // Dwa kliknięcia Send na karcie Docs naraz: wychodzi jedno, do Docs.
    let open!: () => void;
    s.setGate(new Promise<void>((r) => { open = r; }));
    const first = s.post("/api/glauka/draft/send", { draftId: own.j.draft.id, rev: 1 });
    await new Promise((r) => setTimeout(r, 30));
    const second = await s.post("/api/glauka/draft/send", { draftId: own.j.draft.id, rev: 1 });
    assert.equal(second.status, 409, "drugi klik w trakcie wysyłki");
    open();
    const sent = await first;
    assert.deepEqual([sent.j.outcome, sent.j.text, sent.j.next.id, sent.j.next.to.agentId], ["sent", "Sent to Docs.", waitingId, "p:0:3"]);
    // Karta pokazuje teraz szkic dla Invoices; spóźniony Send ze starej karty dostaje 410 i nic nie wychodzi.
    const late = await s.post("/api/glauka/draft/send", { draftId: own.j.draft.id, rev: 1 });
    assert.deepEqual([late.status, late.j.error], [410, "gone"]);
    assert.deepEqual(s.delivered, ["p:0:2"], "Invoices nie dostał nic bez własnego gestu");
    const next = await s.post("/api/glauka/draft/send", { draftId: waitingId, rev: 1 });
    assert.equal(next.j.outcome, "sent");
    assert.deepEqual(s.delivered, ["p:0:2", "p:0:3"]);
  } finally { s.close(); }
});
