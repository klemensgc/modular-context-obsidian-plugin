/** Długa historia odwołanych urządzeń: usługa przycina najstarsze odwołania zamiast odrzucać cały stan,
 *  więc obecne telefony zachowują dostęp. */
import test from "node:test";
import assert from "node:assert/strict";
import { MAX_DEVICES_KEPT, sanitizeRemoteState } from "./state-schema";
import { parseFrameLine } from "./supervisor-frames";
import { RemoteAuthority } from "./authority";
import { deviceRecord, makeDeviceKeys, makeState } from "./testing/fixtures";

const ORIGIN = "https://studio.example-tailnet.ts.net";
const devId = (i: number) => `dev_${i.toString(16).padStart(16, "0")}`;

test("64 revoked + 1 active device: the state is accepted and the active phone keeps access", async () => {
  const mac = await makeDeviceKeys();
  const k = await makeDeviceKeys();
  const active = deviceRecord("dev_aaaaaaaaaaaaaaaa", k);
  const revoked = Array.from({ length: 64 }, (_, i) => deviceRecord(devId(i), k, { revokedAt: 1000 + i }));
  const s = makeState({ origin: ORIGIN, macEcdh: mac.ecdhPub, devices: [...revoked, active] });

  const frame = parseFrameLine(JSON.stringify({ v: 1, t: "remote.state", n: 1, state: s }));
  assert.ok(typeof frame === "object" && frame.t === "remote.state");
  assert.ok(!(frame as any).bad, "frame is not marked bad");
  const auth = new RemoteAuthority();
  auth.hello(Buffer.alloc(32, 9));
  auth.setState((frame as any).state, (frame as any).bad);
  assert.equal(auth.phase, "on");
  assert.ok(auth.state!.devices.some((d) => d.id === active.id && d.revokedAt === null), "active phone stays");
});

test("trimming keeps every active device and the newest revocations, in the original order", async () => {
  const mac = await makeDeviceKeys();
  const k = await makeDeviceKeys();
  // Odwołane w kolejności niemonotonicznej względem czasu odwołania, aktywne przeplecione.
  const revoked = Array.from({ length: 100 }, (_, i) => deviceRecord(devId(i), k, { revokedAt: 5000 + ((i * 37) % 100) }));
  const actives = Array.from({ length: 8 }, (_, i) => deviceRecord(devId(0xa000 + i), k));
  const all = [...revoked];
  actives.forEach((a, i) => all.splice(i * 13, 0, a));
  const out = sanitizeRemoteState(JSON.parse(JSON.stringify(makeState({ origin: ORIGIN, macEcdh: mac.ecdhPub, devices: all }))));
  assert.ok(out, "state accepted");
  assert.equal(out!.devices.length, MAX_DEVICES_KEPT);
  for (const a of actives) assert.ok(out!.devices.some((d) => d.id === a.id), `active ${a.id} kept`);
  const keptRevoked = out!.devices.filter((d) => d.revokedAt !== null).map((d) => d.revokedAt!);
  const cutoff = 5000 + 100 - (MAX_DEVICES_KEPT - actives.length);
  assert.ok(keptRevoked.every((t) => t >= cutoff), "only the newest revocations stay");
  const order = all.map((d) => d.id).filter((id) => out!.devices.some((d) => d.id === id));
  assert.deepEqual(out!.devices.map((d) => d.id), order, "original order");
});

test("a state within the limit is passed through unchanged", async () => {
  const mac = await makeDeviceKeys();
  const k = await makeDeviceKeys();
  const devices = [...Array.from({ length: 63 }, (_, i) => deviceRecord(devId(i), k, { revokedAt: 10 + i })), deviceRecord(devId(999), k)];
  const s = makeState({ origin: ORIGIN, macEcdh: mac.ecdhPub, devices });
  assert.deepEqual(sanitizeRemoteState(JSON.parse(JSON.stringify(s)))!.devices, devices);
});

test("more than 8 active devices is still a bad state, however long the history", async () => {
  const mac = await makeDeviceKeys();
  const k = await makeDeviceKeys();
  const devices = [...Array.from({ length: 70 }, (_, i) => deviceRecord(devId(i), k, { revokedAt: 10 + i })),
    ...Array.from({ length: 9 }, (_, i) => deviceRecord(devId(0xb000 + i), k))];
  assert.equal(sanitizeRemoteState(JSON.parse(JSON.stringify(makeState({ origin: ORIGIN, macEcdh: mac.ecdhPub, devices })))), null);
});
