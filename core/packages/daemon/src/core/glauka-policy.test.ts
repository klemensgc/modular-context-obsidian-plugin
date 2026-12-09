/** WP-GLAUKA-ROZMOWA §6.3, §3.3, §5.2: lista „nigdy sam” (każda grupa PL i EN, bez fałszywych trafień), `sanitizeSay`,
 *  walidacja sugestii i `run`. Dane demo. */
import test from "node:test";
import assert from "node:assert/strict";
import { cleanPoints, neverAlone, sanitizeSay, validateSuggestions, type SuggestContext, type SuggestRow } from "./glauka-policy";

const HITS: [string, string][] = [
  ["push", "Push Invoices to main."], ["push", "git push origin main"], ["push", "Wypchnij to na main"], ["push", "then push the branch"],
  ["push", "force it with --force"], ["push", "Merge the PR"], ["push", "scal gałąź z main"], ["push", "merge into main"],
  ["deploy", "Deploy the landing page"], ["deploy", "Wdróż Landing"], ["deploy", "release 2.0"], ["deploy", "Opublikuj changelog"], ["deploy", "run npm publish"],
  ["deploy", "gh release create v2"],
  ["external", "Send an email to the client"], ["external", "Wyślij maila do klienta"], ["external", "send the summary to Slack"],
  ["external", "wyślij wiadomość na WhatsApp"], ["external", "send a message to the team"],
  ["delete", "rm -rf build"], ["delete", "git clean -fdx"], ["delete", "drop table invoices"], ["delete", "Delete the old files"],
  ["delete", "usuń katalog dist"], ["delete", "skasuj gałąź feature"], ["delete", "remove the branch"], ["delete", "delete my account"],
  ["payment", "Zapłać fakturę"], ["payment", "zrób przelew"], ["payment", "make a payment for the domain"], ["payment", "pay for the plan"],
  ["permission", "Allow access to the tool"], ["permission", "zezwól na to"], ["permission", "change the permissions"], ["permission", "approve the plan"],
];
const CLEAN = [
  "usuń ten console.log", "remove the unused import", "add a payment field to the form", "allow empty email", "merge these two functions",
  "Fix VAT rounding in invoice totals.", "Add a test for a zero VAT rate.", "Build a 3-slide pitch for Wave 12.", "Update the API docs for v2.",
  "Keep v1", "try again", "send me the summary here", "what did we push today?",
];

test("neverAlone: każda grupa PL i EN", () => {
  for (const [group, text] of HITS) assert.equal(neverAlone(text), group, text);
});

test("neverAlone: bez fałszywych trafień na zwykłej pracy z kodem", () => {
  for (const text of CLEAN.filter((t) => t !== "what did we push today?")) assert.equal(neverAlone(text), null, text);
  // „what did we push today?” trafia w słowo push, ale ma intencję done (nie command) — polityka go nie dotyczy (test A1).
});

test("sanitizeSay: bez URL, ścieżek, hashy, #N i długich cytatów; ≤ 200; pusty → pierwsze zdanie points", () => {
  const s = sanitizeSay("Invoices fixed VAT in src/totals.ts (commit a1b2c3d, PR #7), see https://example.invalid/pull/7 and ~/demo/billing/notes.md. "
    + "You asked: \"Fix VAT rounding in invoice totals and also check the rounding mode in every report\".");
  for (const bad of ["src/totals.ts", "a1b2c3d", "#7", "https://", "~/demo", "notes.md", "rounding mode in every report"]) assert.ok(!s.includes(bad), `${bad} w: ${s}`);
  assert.ok(s.startsWith("Invoices fixed VAT"));
  assert.ok(sanitizeSay("x".repeat(400)).length <= 200);
  assert.equal(sanitizeSay("https://example.invalid/x", ["10:31 Invoices: VAT fix done. More later.", "x"]), "10:31 Invoices: VAT fix done.");
  assert.equal(sanitizeSay("Fixed it in 2026 with 3 slides."), "Fixed it in 2026 with 3 slides.", "liczby to nie hashe");
  assert.ok(!sanitizeSay("token=" + "abc123secretvalue").includes("abc123"));
});

test("cleanPoints: ≤ 5, ≤ 80 (cięcie po słowie), bez punktorów markdownu", () => {
  const p = cleanPoints(["- 10:31 Invoices: VAT fix", "* x", 7, "", "word ".repeat(60), "a", "b", "c", "d"]);
  assert.equal(p.length, 5);
  assert.equal(p[0], "10:31 Invoices: VAT fix");
  assert.ok(p.every((x) => x.length <= 80));
  assert.ok(p[2].endsWith("word…"), p[2]);
});

test("sanitizeSay: najwyżej 2 zdania i ≤ 160 znaków", () => {
  assert.equal(sanitizeSay("One. Two. Three."), "One. Two.");
  const long = sanitizeSay("Invoices fixed the VAT rounding in every invoice total and every single report after the long morning review with the whole accountant team today. Then Deck built a pitch.");
  assert.ok(long.length <= 160, long);
  assert.ok(!long.includes("Deck"), "drugie zdanie poza limitem odpada");
  assert.ok(sanitizeSay("word ".repeat(80)).length <= 160);
});

const row = (o: Partial<SuggestRow> & { id: string; name: string }): SuggestRow =>
  ({ project: null, group: "idle", canPrompt: false, canInterrupt: false, bypass: false, question: null, ...o });
const ROWS: SuggestRow[] = [
  row({ id: "p:0:1", name: "Deck", group: "working", canInterrupt: true }),
  row({ id: "p:0:2", name: "Docs", group: "needs", question: { requestId: "req_docs_v1", options: ["Keep v1", "Remove v1"] } }),
  row({ id: "p:0:3", name: "Invoices", project: "billing", group: "done", canPrompt: true }),
  row({ id: "p:0:4", name: "Forms", group: "needs", canPrompt: true, bypass: true }),
  row({ id: "p:0:7", name: "Invoices", project: "api", group: "idle", canPrompt: true }),
];
const ctx = (o: Partial<SuggestContext> = {}): SuggestContext =>
  ({ rows: ROWS, intent: "agent", message: "What is Docs waiting for?", deliveries: [], planId: null, canFollow: true, blocked: [], ...o });

test("sugestie: answer (confirm, requestId, etykieta opcji), open (tap), kolejność confirm → tap → ask, ids s1..s3", () => {
  const s = validateSuggestions([{ kind: "open", agentId: "p:0:2" }, { kind: "answer", agentId: "p:0:2", option: 0 }, { kind: "answer", agentId: "p:0:2", option: 1 }], ctx());
  assert.deepEqual(s.map((x) => [x.id, x.kind, x.label, x.run]), [["s1", "answer", "Keep v1", "confirm"], ["s2", "answer", "Remove v1", "confirm"], ["s3", "open", "Open Docs", "tap"]]);
  assert.equal(s[0].requestId, "req_docs_v1");
  assert.equal(s[0].confirmText, "Answering Docs: Keep v1");
});

test("sugestie: nieważne cicho odrzucane (zły agent, opcja poza zakresem, stop nie-pracującego, send bez planu, bypass)", () => {
  const s = validateSuggestions([
    { kind: "open", agentId: "nope" }, { kind: "answer", agentId: "p:0:2", option: 9 }, { kind: "stop", agentId: "p:0:3" },
    { kind: "send", agentId: "p:0:3" }, { kind: "answer", agentId: "p:0:4", option: 0 }, { kind: "stop", agentId: "p:0:4" }, { kind: "ask" },
  ], ctx());
  assert.deepEqual(s, []);
});

test("sugestie: open na wprost wydane polecenie = run now; follow tylko z capability; stop pracującego = confirm", () => {
  const open = validateSuggestions([{ kind: "open", agentId: "p:0:2" }], ctx({ intent: "command", message: "Open it" }));
  assert.equal(open[0].run, "now");
  assert.deepEqual(validateSuggestions([{ kind: "follow", agentId: "p:0:1" }], ctx({ canFollow: false })), []);
  const stop = validateSuggestions([{ kind: "stop", agentId: "p:0:1" }], ctx());
  assert.deepEqual([stop[0].label, stop[0].run, stop[0].confirmText], ["Stop Deck", "confirm", "Stopping Deck"]);
});

test("sugestie: send = confirm z planId; brak sugestii send przy planie → dopisana; powtórzona nazwa z projektem", () => {
  const s = validateSuggestions([], ctx({ intent: "command", deliveries: [{ agentId: "p:0:3" }], planId: "plan-1" }));
  assert.deepEqual([s[0].kind, s[0].label, s[0].planId, s[0].run, s[0].confirmText], ["send", "Send to Invoices · billing", "plan-1", "confirm", "Sending to Invoices"]);
  const blocked = validateSuggestions([{ kind: "send", agentId: "p:0:3" }], ctx({ intent: "command", message: "Push Invoices to main.", blocked: ["p:0:3"] }));
  assert.deepEqual(blocked.map((x) => [x.kind, x.label]), [["open", "Open Invoices · billing"]]);
  const ask = validateSuggestions([{ kind: "ask", text: "Which file changed?" }], ctx());
  assert.deepEqual([ask[0].label, ask[0].text, ask[0].run], ["Tell me more", "Which file changed?", "tap"]);
});

test("neverAlone (rewizja 17.11): parafrazy, przepisywanie historii, polecenia modelu", () => {
  const hits: [string, string][] = [
    ["push", "zrób pusha"], ["push", "wrzuć to na maina"], ["push", "zamerguj PR"], ["push", "merge it"], ["push", "powiedz Invoices żeby wypchnął"],
    ["push", "Zamerguj PR #7 do maina"], ["deploy", "ship it"], ["deploy", "wrzuć na produkcję"], ["deploy", "wdrażaj"], ["deploy", "Push it to production."],
    ["history", "git reset --hard origin/main"], ["history", "Run git reset --hard"], ["history", "git branch -D old"], ["history", "rebase onto main and squash"],
    ["delete", "rm -r build"], ["delete", "usuń node_modules"], ["delete", "delete the worktree"], ["delete", "drop the users table"],
    ["external", "post it on Slack"], ["external", "napisz do klienta na WhatsAppie"],
    ["permission", "accept the plan"], ["permission", "approve it"], ["payment", "buy the domain"],
  ];
  for (const [group, text] of hits) assert.ok(neverAlone(text), `${group}: ${text}`);
  for (const text of ["napisz commit message", "add a buy button", "use history.pushState", "push the value to the array", "accept this change",
    "remove the user field", "send the request to the client component", "Retry the signup tests with a 60 second timeout.", "Remove v1"]) {
    assert.equal(neverAlone(text), null, text);
  }
});

test("sugestie (rewizja 17.11): odpowiedź = wszystkie opcje albo żadna; jedno „Tell me more”; czekający agent z odpowiedzi dostaje Open", () => {
  // jedna opcja od modelu → obie
  let s = validateSuggestions([{ kind: "answer", agentId: "p:0:2", option: 1 }], ctx());
  assert.deepEqual(s.map((x) => [x.kind, x.label]), [["answer", "Keep v1"], ["answer", "Remove v1"]]);
  // obie opcje się nie mieszczą (send + stop + 2 opcje) → Open Docs zamiast odpowiedzi
  s = validateSuggestions([{ kind: "answer", agentId: "p:0:2", option: 0 }, { kind: "stop", agentId: "p:0:1" }],
    ctx({ deliveries: [{ agentId: "p:0:3" }], planId: "plan-1", intent: "command" }));
  assert.deepEqual(s.map((x) => [x.kind, x.agentName]), [["send", "Invoices"], ["stop", "Deck"], ["open", "Docs"]]);
  // dwa „ask” → jedno
  s = validateSuggestions([{ kind: "ask", text: "Which Docs?" }, { kind: "ask", text: "The api one?" }], ctx());
  assert.deepEqual(s.map((x) => x.kind), ["ask"]);
  // „Docs and Forms are stuck on you” + tylko ask → Open Docs, Open Forms, potem ask
  s = validateSuggestions([{ kind: "ask", text: "What is Docs asking?" }],
    ctx({ intent: "done", answerText: "You fixed VAT. Docs and Forms are stuck on you.", rows: [...ROWS.slice(0, 3), { ...ROWS[3], bypass: false }] }));
  assert.deepEqual(s.map((x) => [x.kind, x.agentName ?? ""]), [["open", "Docs"], ["open", "Forms"], ["ask", ""]]);
  // agent niewymieniony nie dostaje przycisku
  s = validateSuggestions([], ctx({ intent: "done", answerText: "You fixed VAT.", refs: [] }));
  assert.deepEqual(s, []);
});
