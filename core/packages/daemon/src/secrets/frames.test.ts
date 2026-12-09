/** Sejf 1A: ramki stdin (kontrakt §2) i liczniki okienkowe (§7). */
import test from "node:test";
import assert from "node:assert/strict";
import { parseGrant, parseVaultFrame, VaultFrameDecoder } from "./frames";
import { WindowCounter } from "./limits";
import { cleanText, LIMITS } from "./wire";

const base = { id: "gr_0000000000000001", records: ["rec_0000000000000001"], scope: "agent", reveal: false,
  subject: { kind: "agent", agent: "claude", pid: 4312, startedAt: 1795000000, label: "Docs" }, project: null,
  createdAt: 1795000100, expiresAt: 1795000100 + 3600, maxUses: null, uses: 0 };

test("dzierżawa: sufit 24 h, rekordy 1–8, zakres, podmiot, projekt", () => {
  assert.equal(typeof parseGrant(base), "object");
  assert.equal(parseGrant({ ...base, expiresAt: base.createdAt + 86_400 }) !== "too-long", true);
  assert.equal(parseGrant({ ...base, expiresAt: base.createdAt + 86_401 }), "too-long");
  assert.equal(parseGrant({ ...base, records: [] }), "bad-records");
  assert.equal(parseGrant({ ...base, records: Array.from({ length: 9 }, (_, i) => `rec_000000000000000${i}`) }), "bad-records");
  assert.equal(parseGrant({ ...base, scope: "any" }), "bad-scope");
  assert.equal(parseGrant({ ...base, scope: "session" }), "bad-scope");
  assert.equal(parseGrant({ ...base, subject: { ...base.subject, pid: undefined } }), "no-subject");
  assert.equal(parseGrant({ ...base, scope: "project", project: "docs" }), "no-project");
  assert.equal(typeof parseGrant({ ...base, scope: "project", project: "/Users/x/docs" }), "object");
});

test("ramki: v:1, nieznane t, cudze t ciche, zły klucz hello", () => {
  assert.equal(parseVaultFrame("{"), "json");
  assert.equal(parseVaultFrame(JSON.stringify({ t: "vault.hello", key: "AA" })), "bad-shape");
  assert.equal(parseVaultFrame(JSON.stringify({ v: 1, t: "vault.hello", key: "AA" })), "bad-shape");
  assert.equal(parseVaultFrame(JSON.stringify({ v: 1, t: "vault.approve" })), "unknown-t");
  assert.equal(parseVaultFrame(JSON.stringify({ v: 1, t: "remote.hello" })), "other");
  const key = Buffer.alloc(32, 7).toString("base64url");
  const f = parseVaultFrame(JSON.stringify({ v: 1, t: "vault.hello", key }));
  assert.ok(typeof f === "object" && f.t === "vault.hello" && f.key.length === 32);
  const g = parseVaultFrame(JSON.stringify({ v: 1, t: "vault.grants", n: 1, state: "ready", grants: [base, { ...base, id: "gr_0000000000000002", expiresAt: base.createdAt + 90_000 }] }));
  assert.ok(typeof g === "object" && g.t === "vault.grants");
  assert.equal(g.grants.length, 1);
  assert.deepEqual(g.rejected, ["too-long"]);
});

test("dekoder: linie dzielone między porcje, za długa linia odrzucona w całości, pozostałe działają", () => {
  const got: string[] = [], skips: string[] = [];
  const d = new VaultFrameDecoder((f) => got.push(f.t), (w) => skips.push(w));
  const line = JSON.stringify({ v: 1, t: "vault.decision", requestId: "req_0000000000000001", decision: "denied" }) + "\n";
  d.push(line.slice(0, 10)); d.push(line.slice(10));
  d.push("x".repeat(LIMITS.frameLineMax + 10));
  d.push("\n" + line + JSON.stringify({ v: 1, t: "remote.state", n: 1 }) + "\n");
  assert.deepEqual(got, ["vault.decision", "vault.decision"]);
  // szlif 6: `unverified` jest poprawną decyzją, inne słowa nie
  const fd = new VaultFrameDecoder((f) => got.push(f.t === "vault.decision" ? f.decision : f.t), () => got.push("skip"));
  fd.push(Buffer.from(JSON.stringify({ v: 1, t: "vault.decision", requestId: "req_0000000000000001", decision: "unverified" }) + "\n" + JSON.stringify({ v: 1, t: "vault.decision", requestId: "req_0000000000000001", decision: "maybe" }) + "\n"));
  assert.deepEqual(got.slice(-2), ["unverified", "skip"]);
  assert.deepEqual(skips, ["too-long"]);
});

test("tekst od agenta: bez znaków sterujących i kierunku, przycięty", () => {
  assert.equal(cleanText("a‮b\nc\u0007", 200), "a b c");
  assert.equal(cleanText("x".repeat(500), 200)!.length, 200);
  assert.equal(cleanText("   ", 10), null);
  assert.equal(cleanText(5, 10), null);
});

test("licznik okienkowy: limit, czas do zwolnienia, okno przesuwne", () => {
  let now = 0;
  const c = new WindowCounter(2, 60_000, () => now);
  assert.equal(c.take("a"), 0);
  assert.equal(c.take("a"), 0);
  assert.equal(c.take("a"), 60);
  assert.equal(c.take("b"), 0);
  now = 60_001;
  assert.equal(c.take("a"), 0);
});
