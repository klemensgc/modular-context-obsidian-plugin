/** WP-REMOTE fala 3: oczekujące urządzenia (plan §6) — limit, zastąpienie, wygaśnięcie, zgoda, odmowa. */
import test from "node:test";
import assert from "node:assert/strict";
import { PENDING_MAX, PendingDevices } from "./pending";
import { makeDeviceKeys, deviceRecord, makeState } from "./testing/fixtures";
import { pendingWords } from "./words";

async function dev(id: string) {
  const k = await makeDeviceKeys();
  return { keys: k, d: { id, name: "Test Phone", kind: "iphone" as const, signPub: k.signPub, ecdhPub: k.ecdhPub } };
}

test("najwyżej 3 naraz; ten sam klucz zastępuje stary wpis", async () => {
  const clock = { now: 1_000 };
  const p = new PendingDevices(() => clock.now);
  const a = await dev("dev_00000000000000a1"), b = await dev("dev_00000000000000b1"), c = await dev("dev_00000000000000c1"), d = await dev("dev_00000000000000d1");
  const e1 = p.add(a.d)!;
  assert.ok(e1 && /^pend_[0-9a-f]{16}$/.test(e1.id));
  assert.equal(e1.expiresAt, 1_000 + 120_000);
  assert.equal(e1.words, pendingWords(e1.id, a.d.signPub));
  assert.ok(p.add(b.d));
  assert.ok(p.add(c.d));
  assert.equal(p.syncList().length, PENDING_MAX);
  assert.equal(p.add(d.d), null, "czwarty inny klucz odrzucony");
  const e1b = p.add({ ...a.d, id: "dev_00000000000000a2" })!;
  assert.ok(e1b, "ten sam klucz przy pełnej liście zastępuje");
  assert.notEqual(e1b.id, e1.id);
  assert.equal(p.get(e1.id), null);
  assert.equal(p.syncList().length, 3);
  const s = p.syncList().find((x) => x.id === e1b.id)!;
  assert.equal(s.words, e1b.words);
  assert.equal(s.via, "passkey");
});

test("wygaśnięcie po 120 s (zegar wstrzykiwany)", async () => {
  const clock = { now: 0 };
  const p = new PendingDevices(() => clock.now);
  const a = await dev("dev_00000000000000a1");
  const e = p.add(a.d)!;
  clock.now = 119_999;
  assert.equal(p.get(e.id)!.phase, "pending");
  clock.now = 120_000;
  assert.equal(p.get(e.id)!.phase, "expired");
  assert.equal(p.syncList().length, 0);
  clock.now = 120_000 + 120_000;
  assert.equal(p.get(e.id), null, "rozstrzygnięty wpis znika po 120 s");
});

test("zgoda po nowym stanie z tym urządzeniem; inny klucz pod tym id nie jest zgodą; odmowa ramką", async () => {
  const p = new PendingDevices(() => 5);
  const a = await dev("dev_00000000000000a1"), b = await dev("dev_00000000000000b1");
  const ea = p.add(a.d)!, eb = p.add(b.d)!;
  const mac = await makeDeviceKeys();
  // Pod id `a` inny klucz — nie zgoda.
  assert.deepEqual(p.reconcile(makeState({ macEcdh: mac.ecdhPub, devices: [deviceRecord(a.d.id, b.keys)] })), []);
  assert.equal(p.get(ea.id)!.phase, "pending");
  const ok = p.reconcile(makeState({ macEcdh: mac.ecdhPub, devices: [deviceRecord(a.d.id, a.keys, { approvedVia: "mac" })] }));
  assert.deepEqual(ok.map((x) => x.id), [ea.id]);
  assert.equal(p.get(ea.id)!.phase, "approved");
  assert.ok(p.deny(eb.id));
  assert.equal(p.get(eb.id)!.phase, "denied");
  assert.equal(p.deny(eb.id), false, "drugi deny bez skutku");
  assert.equal(p.syncList().length, 0);
});
