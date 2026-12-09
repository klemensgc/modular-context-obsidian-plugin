/** WP-REMOTE §5.3: operacje usługi nakładane od razu, trzymane do ack, nakładane ponownie po nowym state;
 *  syncPayload z MAC; zero dysku. */
import test from "node:test";
import assert from "node:assert/strict";
import { RemoteAuthority, syncMac } from "./authority";
import { deviceRecord, makeDeviceKeys, makeState } from "./testing/fixtures";

test("fazy: bez hello no-supervisor; po hello off; po state on; zły state bad-state; enabled:false wymazuje", async () => {
  const mac = await makeDeviceKeys();
  const a = new RemoteAuthority({ now: () => 1000 });
  assert.equal(a.phase, "no-supervisor");
  assert.equal(a.syncPayload("n"), null);
  assert.equal(a.hello(Buffer.alloc(32, 1)), true);
  assert.equal(a.hello(Buffer.alloc(32, 2)), false, "druga hello nie podmienia klucza");
  assert.equal(a.phase, "off");
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub }));
  assert.equal(a.phase, "on");
  a.setState(null, true);
  assert.equal(a.phase, "bad-state");
  assert.equal(a.state, null);
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub }));
  a.setState(makeState({ origin: "http://localhost:1", enabled: false, macEcdh: mac.ecdhPub }));
  assert.equal(a.phase, "off");
  assert.equal(a.state, null, "sekrety wymazane przy wyłączeniu");
});

test("ops: nakładane od razu, trzymane do ack, nakładane ponownie po nowym state; numeracja od ack", async () => {
  const mac = await makeDeviceKeys();
  const k = await makeDeviceKeys();
  const a = new RemoteAuthority({ now: () => 5000 });
  a.hello(Buffer.alloc(32, 1));
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub, ack: 40, rev: 7 }));
  assert.equal(a.addOp({ op: "device.add", device: deviceRecord("dev_aaaaaaaaaaaaaaaa", k) })!.n, 41, "n startuje od ack");
  assert.equal(a.state!.devices.length, 1, "od razu w widoku");
  a.addOp({ op: "auth.lock", at: 4000 });
  assert.deepEqual(a.state!.account.lock, { at: 4000, reason: "too-many-failures" });
  // Nowy state bez potwierdzenia (ack 40): obie operacje nałożone ponownie.
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub, ack: 40, rev: 8 }));
  assert.equal(a.state!.devices.length, 1);
  assert.ok(a.state!.account.lock);
  assert.deepEqual(a.pendingOps.map((o) => o.n), [41, 42]);
  // Aplikacja zapisała 41 (urządzenie jest już w rekordzie), 42 jeszcze nie.
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub, ack: 41, rev: 9, devices: [deviceRecord("dev_aaaaaaaaaaaaaaaa", k)] }));
  assert.deepEqual(a.pendingOps.map((o) => o.n), [42]);
  assert.equal(a.state!.devices.length, 1, "bez duplikatu");
  // Odblokowanie na Macu = ack 42 i lock null.
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub, ack: 42, rev: 10, devices: [deviceRecord("dev_aaaaaaaaaaaaaaaa", k)] }));
  assert.equal(a.state!.account.lock, null);
  assert.equal(a.pendingOps.length, 0);
  // touch: tylko najnowszy na urządzenie.
  a.addOp({ op: "device.touch", id: "dev_aaaaaaaaaaaaaaaa", lastSeenAt: 10, seq: 3 });
  a.addOp({ op: "device.touch", id: "dev_aaaaaaaaaaaaaaaa", lastSeenAt: 20, seq: 9 });
  assert.equal(a.pendingOps.length, 1);
  assert.equal(a.state!.devices[0].seq, 9);
});

test("syncPayload: payload z nonce i ops, MAC zgodny na surowym napisie", async () => {
  const mac = await makeDeviceKeys();
  const key = Buffer.alloc(32, 3);
  const a = new RemoteAuthority({ now: () => 77 });
  a.hello(key);
  a.setState(makeState({ origin: "http://localhost:1", macEcdh: mac.ecdhPub, rev: 5 }));
  a.addOp({ op: "auth.lock", at: 70 });
  const out = a.syncPayload("AAECAwQFBgcICQoLDA0ODw", { gate: "listening" })!;
  assert.equal(out.mac, syncMac(key, out.payload));
  const p = JSON.parse(out.payload);
  assert.deepEqual(p, { v: 1, nonce: "AAECAwQFBgcICQoLDA0ODw", at: 77, rev: 5, status: { gate: "listening" }, pending: [], ops: [{ op: "auth.lock", at: 70, n: 1 }] });
  for (const secret of ["sessionKey", "hash", "salt", "supKey"]) assert.equal(out.payload.includes(secret), false, secret);
});
